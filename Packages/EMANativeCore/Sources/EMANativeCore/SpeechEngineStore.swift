// SPDX-License-Identifier: Apache-2.0
import Foundation
import CEMACore
import EMATextPipeline

/// The networks of this process, one set at a time, shared by every speech service. iOS keeps one audio unit per voice in the
/// same extension process; without sharing, every voice the listener tries would load its own copy.
///
/// `gate` is held while networks load, so only worker threads may wait for it. `lock` guards the fields for a few
/// instructions: control threads and the memory pressure handler take only this one and never wait for a load.
public final class SpeechEngineStore: @unchecked Sendable {
    public static let process = SpeechEngineStore()

    /// Which networks: the built-in voice (no pack), or a pack in the version that is on disk. A pack that was downloaded
    /// again has other file stamps, so nothing that was learned about the old files sticks to it.
    struct Source: Equatable {
        var pack: SystemVoiceCatalog.Pack?, files: [FileStamp] = []
        var kind: String { pack?.kind.rawValue ?? SpeechEngineStore.builtInKind }
    }
    /// One request's hold on an engine. The networks stay in memory until `finish`, whatever the store does meanwhile.
    final class Lease {
        let source: Source, voice: String
        private(set) var engine: VoiceEngine?
        /// Characters this request has spoken so far.
        var spokenUnits = 0
        private var end: ((Lease, Bool) -> Void)?
        private let onRest: ((Bool) -> Void)?
        /// The host pulls no audio, so the networks have nothing to do.
        var isResting = false { didSet { if isResting != oldValue { onRest?(isResting) } } }
        fileprivate init(_ source: Source, voice: String, engine: VoiceEngine, onRest: ((Bool) -> Void)?, end: @escaping (Lease, Bool) -> Void) {
            self.source = source; self.voice = voice; self.engine = engine; self.onRest = onRest; self.end = end
        }
        func finish(spokenToEnd: Bool) {
            guard let end else { return }
            self.end = nil; isResting = false; engine = nil
            end(self, spokenToEnd)
        }
        deinit { finish(spokenToEnd: false) }
    }
    enum Answer { case ready(Lease, loadMs: Double?), refused(String), stopped }
    /// Loads networks; asks between two of them whether to stop and throws `EMAError.cancelled` then.
    typealias Loader = (Source, NativeSpeechService.Configuration, @escaping () -> Bool) throws -> VoiceEngine

    static let builtInKind = "ema"
    /// Private memory in megabytes when loaded and at rest, and at the peak while speaking (rates of 50 to 100 %). Measured on
    /// Linux with the options and chunk limits of the speech service, large blocks going back to the system at once
    /// (BenchmarkTests.testMemoryOfEachVoice). The weights of the downloaded voices are mapped files and not part of it. Not measured on an iPhone.
    static let measuredMemory: [String: (rest: Int, peak: Int)] = [builtInKind: (64, 92), "enpe": (25, 95), "antalia": (40, 78),
                                                                    "okur": (56, 88), "ahenk": (15, 46), "seda": (18, 46), "neo": (30, 44)]
    /// What the process must still be allowed to use before a voice is loaded: the peak and a fifth more.
    static func requiredMemory(_ kind: String) -> Int { (measuredMemory[kind]?.peak ?? 0) * 1_048_576 * 6 / 5 }
    /// The same before each section of a voice that is loaded already.
    static func sectionMemory(_ kind: String) -> Int { measuredMemory[kind].map { ($0.peak - $0.rest) * 1_048_576 * 6 / 5 } ?? 0 }
    /// Seconds EMA stands in for a voice that could not be used. Not asked again for every item: each attempt would unload EMA.
    enum Pause { static let damaged = 3600, memory = 300, memoryShared = 30, synthesis = 60, blocked = 60, locked = 5 }

    private let load: Loader
    private let gate = NSLock(), lock = NSLock()
    // Guarded by `lock`.
    private var loaded: (source: Source, engine: VoiceEngine)?
    private var loading: Source?
    private var leases = 0, uses = 0
    private var lastUse = DispatchTime.now()
    private var pressureEnds = DispatchTime(uptimeNanoseconds: 0)
    private var newest: (ticket: UInt64, kind: String) = (0, SpeechEngineStore.builtInKind)
    private var refusals: [String: (source: Source, until: DispatchTime, reason: String)] = [:]
    private var crashGuard: VoiceCrashGuard?
    /// Seconds without a request after which networks may go when memory is critically short.
    var quietTime = 3.0

    public convenience init() { self.init(load: Self.loadEngine) }
    init(load: @escaping Loader) { self.load = load }

    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    // MARK: Control thread

    /// Notes the newest request of the process, so that a load nobody waits for any more can stop.
    func announce(_ identifier: String?) -> UInt64 { locked { newest = (newest.ticket + 1, Self.kind(of: identifier)); return newest.ticket } }
    var currentTicket: UInt64 { locked { newest.ticket } }
    var isLoaded: Bool { locked { loaded != nil || loading != nil } }

    /// "enpe", "antalia" or "ema" (also for an identifier nobody knows).
    static func kind(of identifier: String?) -> String {
        guard let identifier, identifier.hasPrefix(SystemVoiceCatalog.identifierPrefix) else { return builtInKind }
        let parts = identifier.dropFirst(SystemVoiceCatalog.identifierPrefix.count).split(separator: ".")
        return parts.count > 1 ? String(parts[0]) : builtInKind
    }

    /// Call this from a memory pressure source, on any thread. It returns at once, also while networks load.
    /// Critical: a downloaded voice gives way to EMA (a running request changes over before its next section, a load stops
    /// before its next network), and EMA goes when nobody has spoken for a moment. Warning: only networks that are not in use go.
    /// EMA is never dropped in the middle of a request.
    public func pressure(critical: Bool) {
        let (now, wait) = locked { () -> (Bool, Double?) in
            let idle = leases == 0 && loading == nil, quiet = Double(DispatchTime.now().uptimeNanoseconds - lastUse.uptimeNanoseconds) / 1e9
            guard critical else { return (idle && quiet > 10, nil) }
            pressureEnds = .now() + .seconds(60)
            for source in [loaded?.source, loading] { if let source, source.pack != nil { refuse(source, "memory-pressure", Pause.memory) } }
            return idle && (loaded?.source.pack != nil || quiet >= quietTime) ? (true, nil) : (false, idle ? quietTime - quiet : nil)
        }
        // Freeing networks takes up to some hundred milliseconds: not on the caller's thread.
        if now { DispatchQueue.global(qos: .userInitiated).async { [self] in dropUnused(since: nil) } }
        else if let wait { dropLater(after: wait) }
    }

    /// Frees the networks. A running request keeps its own until it ends.
    func release() {
        do { _ = locked { () -> VoiceEngine? in defer { loaded = nil }; return loaded?.engine } }
        ema_memory_give_back()
    }
    private func dropUnused(since mark: Int?) {
        let dropped = locked { () -> VoiceEngine? in
            guard leases == 0, loading == nil, mark == nil || mark == uses else { return nil }
            defer { loaded = nil }
            return loaded?.engine
        } != nil
        if dropped { ema_memory_give_back() }
    }
    private func dropLater(after seconds: Double) {
        let mark = locked { uses }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(seconds, 0)) { [weak self] in self?.dropUnused(since: mark) }
    }

    // MARK: Worker threads

    /// The voice of a downloaded pack; nil when `identifier` does not name one. A screen-reader user must never be left without
    /// speech, so a deleted, damaged or too large pack is refused with a reason, and the built-in voice speaks.
    func optional(_ identifier: String?, units: Int, ticket: UInt64, config: NativeSpeechService.Configuration, isAbandoned: @escaping () -> Bool) -> Answer? {
        guard let identifier, Self.kind(of: identifier) != Self.builtInKind, config.voiceCatalogURL != nil else { return nil }
        guard let (source, voice) = Self.find(identifier, config), let pack = source.pack else { return .refused("voice-not-installed") }
        if let old = refusal(of: source) { return .refused(old) }
        func no(_ reason: String, _ seconds: Int) -> Answer { locked { refuse(source, reason, seconds) }; return .refused(reason) }
        func fits(with more: Int) -> Bool { let free = config.availableMemory(); return free <= 0 || Double(free + more) >= Double(Self.requiredMemory(source.kind)) * config.memoryMargin }

        let old = locked { loaded?.source }, isNew = old != source
        // Before the first unlock after a restart the files are there but closed. That is no damage: the voice comes back with the unlock.
        if isNew, let root = config.voicesDirectory, !pack.files.allSatisfy({ canOpen(root.appendingPathComponent("\(pack.id)/\($0.name)")) }) { return no("device-locked", Pause.locked) }
        // If it does not even fit without the networks that are loaded now, these can stay.
        if isNew, !fits(with: (Self.measuredMemory[old?.kind ?? ""]?.rest ?? 0) * 1_048_576) { return no("low-memory", Pause.memory) }
        let watcher = guardian(config)
        let signature = "\(config.environmentSignature)|\(pack.files.map { "\($0.name):\($0.bytes)" }.joined(separator: ","))"
        // Longer requests are not more dangerous than this: their chunks are no longer.
        let length = min(units, 600)
        let step = watcher.enter(pack.id, signature: signature, units: length, loading: isNew)
        guard step.allowed else { return no("blocked-after-stop", Pause.blocked) }
        func leave(_ spoken: Int, _ toEnd: Bool) { if step.armed { watcher.leave(pack.id, units: toEnd ? length : min(spoken, length), spokenToEnd: toEnd) } }

        let answer = engine(for: source, voice: voice, asked: pack.kind.rawValue, ticket: ticket, config: config, isAbandoned: isAbandoned,
                            onFinish: leave, onRest: step.armed ? { watcher.rest(pack.id, resting: $0) } : nil, fits: { fits(with: 0) })
        switch answer {
        case .ready: return answer
        case .stopped: leave(0, false); return refusal(of: source).map { .refused($0) } ?? .stopped
        case .refused(let reason):
            leave(0, false)
            // Memory that another request still holds comes back soon.
            return no(reason, reason == "low-memory" ? (locked { leases } > 0 ? Pause.memoryShared : Pause.memory) : Pause.damaged)
        }
    }

    /// EMA. `asked` is the voice the request wanted, if EMA only stands in for it.
    func builtIn(asked identifier: String?, ticket: UInt64, config: NativeSpeechService.Configuration, isAbandoned: @escaping () -> Bool) -> Answer {
        engine(for: Source(), voice: "", asked: Self.kind(of: identifier), ticket: ticket, config: config, isAbandoned: isAbandoned, onFinish: { _, _ in }, onRest: nil, fits: { true })
    }

    private func engine(for source: Source, voice: String, asked: String, ticket: UInt64, config: NativeSpeechService.Configuration, isAbandoned: @escaping () -> Bool,
                        onFinish: @escaping (Int, Bool) -> Void, onRest: ((Bool) -> Void)?, fits: () -> Bool) -> Answer {
        /// Call with `lock` held.
        func hold(_ engine: VoiceEngine) -> Lease {
            leases += 1; uses += 1
            return Lease(source, voice: voice, engine: engine, onRest: onRest) { [self] lease, toEnd in ended(); onFinish(lease.spokenUnits, toEnd) }
        }
        func current() -> Lease? { locked { loaded.flatMap { $0.source == source ? hold($0.engine) : nil } } }
        if let lease = current() { return .ready(lease, loadMs: nil) }     // the usual case; does not wait for another load
        gate.lock(); defer { gate.unlock() }
        if let lease = current() { return .ready(lease, loadMs: nil) }     // somebody else loaded it meanwhile
        /// The request is over and the newest one in the process needs other networks. Without a newer request the load goes on:
        /// the next one will probably want the same voice.
        func isObsolete() -> Bool {
            isAbandoned() && locked { newest.ticket > ticket && newest.kind != source.kind && newest.kind != asked }
        }
        if isObsolete() { return .stopped }
        release()                                                          // the old networks first: never two sets on purpose
        guard fits() else { return .refused("low-memory") }
        locked { loading = source }
        defer { locked { loading = nil } }
        let start = DispatchTime.now()
        do {
            let engine = try load(source, config) { [self] in isObsolete() || refusal(of: source) != nil }
            return .ready(locked { loaded = (source, engine); return hold(engine) }, loadMs: VoiceProgress.ms(since: start))
        } catch EMAError.cancelled { return .stopped } catch { return .refused("load-" + NativeSpeechService.category(error)) }
    }

    private func ended() {
        let underPressure = locked { () -> Bool in leases -= 1; lastUse = .now(); return leases == 0 && lastUse < pressureEnds }
        if underPressure { dropLater(after: quietTime) }
    }

    /// Asked before every section of a downloaded voice: why EMA should read on, nil = go on.
    func reasonToChangeOver(_ lease: Lease, config: NativeSpeechService.Configuration) -> String? {
        guard lease.source.pack != nil else { return nil }
        if let reason = refusal(of: lease.source) { return reason }
        let free = config.availableMemory()
        guard free > 0, free < Self.sectionMemory(lease.source.kind) else { return nil }
        setAside(lease.source, "low-memory", Pause.memory)
        return "low-memory"
    }
    /// Do not use these networks for a while, and do not keep them.
    func setAside(_ source: Source, _ reason: String, _ seconds: Int) { locked { refuse(source, reason, seconds) }; forget(source) }
    /// The next request loads these networks again.
    func forget(_ source: Source) { if locked({ loaded?.source == source }) { release() } }

    /// Call with `lock` held.
    private func refuse(_ source: Source, _ reason: String, _ seconds: Int) {
        if let id = source.pack?.id { refusals[id] = (source, .now() + .seconds(seconds), reason) }
    }
    private func refusal(of source: Source) -> String? {
        locked {
            guard let id = source.pack?.id, let old = refusals[id] else { return nil }
            if old.source == source, .now() < old.until { return old.reason }
            refusals[id] = nil
            return nil
        }
    }
    private func guardian(_ config: NativeSpeechService.Configuration) -> VoiceCrashGuard {
        locked {
            if let known = crashGuard, known.url == config.voiceGuardURL, config.voiceGuardStore == nil || known.store?.name == config.voiceGuardStore?.name { return known }
            let new = VoiceCrashGuard(url: config.voiceGuardURL, store: config.voiceGuardStore)
            crashGuard = new
            return new
        }
    }
    /// The voice to load before the first request: the one the listener used last, also in an earlier process.
    func lastVoice(config: NativeSpeechService.Configuration) -> String? { guardian(config).lastVoice }
    func remember(voice: String?, config: NativeSpeechService.Configuration) { guardian(config).remember(voice: Self.kind(of: voice) == Self.builtInKind ? nil : voice) }

    // MARK: Files

    var canOpen: (URL) -> Bool = { url in
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        if file >= 0 { close(file) }
        return file >= 0
    }

    private static func loadEngine(_ source: Source, _ config: NativeSpeechService.Configuration, _ shouldStop: @escaping () -> Bool) throws -> VoiceEngine {
        guard let pack = source.pack else { return try EMASynthesizer(modelDirectory: config.modelDirectory, configuration: config.synthesizer, shouldStop: shouldStop) }
        guard let root = config.voicesDirectory else { throw EMAError.modelMissing("voices") }
        let folder = root.appendingPathComponent(pack.id, isDirectory: true)
        switch pack.kind {
        case .enpe: return try EnpeEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        case .antalia: return try AntaliaEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        case .okur: return try OkurEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        case .ahenk: return try AhenkEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        case .seda: return try SedaEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        case .neo: return try NeoEngine(directory: folder, configuration: config.packSynthesizer, shouldStop: shouldStop)
        }
    }

    /// The catalog entry of a voice, if every file of its pack is there with the right size.
    private static func find(_ identifier: String, _ config: NativeSpeechService.Configuration) -> (Source, voice: String)? {
        guard let catalog = config.voiceCatalogURL, let root = config.voicesDirectory else { return nil }
        for pack in SystemVoiceCatalog.read(from: catalog).packs {
            guard let voice = pack.voices.first(where: { SystemVoiceCatalog.identifier(kind: pack.kind, voice: $0.id) == identifier }) else { continue }
            let folder = root.appendingPathComponent(pack.id, isDirectory: true)
            let stamps = pack.files.compactMap { file in FileStamp(folder.appendingPathComponent(file.name)).flatMap { $0.size == file.bytes ? $0 : nil } }
            return !stamps.isEmpty && stamps.count == pack.files.count ? (Source(pack: pack, files: stamps), voice.id) : nil
        }
        return nil
    }

    // MARK: Dictionary

    private let dictionaryLock = NSLock()      // workers only; held while the rules are compiled
    private var dictionary: (file: FileStamp?, matcher: PronunciationMatcher, status: String)?
    private var bundled: PronunciationMatcher?
    var readSnapshot: (URL) -> (rules: [PronunciationHint], matcher: PronunciationMatcher?, status: DictionarySnapshot.Status) = { DictionarySnapshot.load(from: $0) }

    /// The listener's rules, compiled once per version of the file.
    func matcher(config: NativeSpeechService.Configuration) -> (matcher: PronunciationMatcher, status: String) {
        dictionaryLock.lock(); defer { dictionaryLock.unlock() }
        let stamp = config.dictionarySnapshotURL.flatMap { FileStamp($0) }
        if let known = dictionary, known.file == stamp { return (known.matcher, known.status) }
        var status = "none"
        if let url = config.dictionarySnapshotURL {
            let result = readSnapshot(url)
            switch result.status {
            case .loaded(let count, let age):
                // An empty dictionary is a choice of the listener, not a reason to use the bundled rules.
                let known = (stamp, result.matcher ?? .empty, "snapshot(\(count),\(age)d)")
                dictionary = known
                return (known.1, known.2)
            case .missing: status = "snapshot-missing"
            case .corrupt: status = "snapshot-corrupt"
            case .unsupportedSchema: status = "snapshot-schema"
            case .unreadable: status = "snapshot-locked"
            }
        }
        if bundled == nil, let url = config.bundledDictionaryURL, let data = try? Data(contentsOf: url), let rules = try? JSONDecoder().decode([PronunciationHint].self, from: data) {
            bundled = try? PronunciationMatcher(rules: rules)
        }
        if bundled != nil { status += "+bundled" }
        let matcher = bundled ?? .empty
        // Before the first unlock after a restart the file cannot be read although it is there: ask again next time.
        if status.hasPrefix("snapshot-locked") { dictionary = nil } else { dictionary = (stamp, matcher, status) }
        return (matcher, status)
    }
}

/// Identity of a file version. Files that are replaced with rename(2) get a new inode every time.
struct FileStamp: Equatable {
    let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int
    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        inode = UInt64(info.st_ino); size = Int64(info.st_size)
        #if canImport(Darwin)
        seconds = info.st_mtimespec.tv_sec; nanoseconds = info.st_mtimespec.tv_nsec
        #else
        seconds = info.st_mtim.tv_sec; nanoseconds = info.st_mtim.tv_nsec
        #endif
    }
}
