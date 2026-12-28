// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Remembers, across process deaths, which downloaded voice was being loaded or was speaking when the extension was killed.
/// iOS gives no notice before a memory kill, so an entry is written BEFORE the dangerous step and removed after it; an entry
/// left by a process that no longer exists means that it died inside the step. Contains no text, only pack ids and numbers.
/// No file locks: a process suspended while it holds a lock in a shared container is killed by iOS (0xdead10cc).
final class VoiceCrashGuard: @unchecked Sendable {
    struct Entry: Codable, Equatable {
        /// Files, app and system the numbers below belong to; anything else starts from zero.
        var signature = ""
        /// Process inside the dangerous step and when it entered, nil = none.
        var armedBy: Int32?
        var armedAt: Double?
        var deaths = 0
        var blockedUntil: Double = 0
        /// Longest request (UTF-16 units) this pack has spoken to its end on this device.
        var provenUnits = 0
    }
    private struct Store: Codable {
        var schema = 1
        var packs: [String: Entry] = [:]
        /// Voice of the last request, so that a new process can load it before it is asked to speak.
        var lastVoice: String?
    }

    static let fileName = "optional-voice-guard-v1.json"
    /// EMA speaks this long after the n-th death in a row; the last value repeats.
    static let pauses: [Double] = [10 * 60, 24 * 3600, 30 * 24 * 3600]
    /// A marker older than this belongs to a process that is gone, whoever has its number now.
    static let longestStep: Double = 3600

    let url: URL?
    /// Where the record is; nil = there is no guard.
    let store: RecordStore?
    private let record: String
    private let process: Int32
    private let now: () -> Double
    private let isRunning: (Int32) -> Bool
    private let lock = NSLock()
    /// Requests of this process inside the dangerous step, per pack.
    private var inside: [String: Int] = [:]
    /// Packs this process has marked: a marker with our number on any other is from a process before us that had the same number.
    private var marked = Set<String>()
    private var rememberedVoice: String??

    init(url: URL?, store: RecordStore? = nil, process: Int32 = getpid(), now: @escaping () -> Double = { Date().timeIntervalSince1970 },
         isRunning: @escaping (Int32) -> Bool = VoiceCrashGuard.processExists) {
        self.url = url; self.store = store ?? url.map { .folder($0.deletingLastPathComponent(), name: "file") }; record = url?.lastPathComponent ?? Self.fileName
        self.process = process; self.now = now; self.isRunning = isRunning
    }

    /// iOS may run one extension process per host, so a marker can belong to a living one. Signal 0 only asks; "no such process"
    /// is the answer for a dead one. A system that does not even say that about an impossible number tells nothing: then the
    /// process counts as dead, because a needless pause is better than a kill that repeats.
    static func processExists(_ id: Int32) -> Bool {
        func missing(_ id: Int32) -> Bool { kill(id, 0) != 0 && errno == ESRCH }
        return missing(.max) && !missing(id)
    }

    private func load() -> Store {
        guard let data = store?.read(record), data.count < 65_536, let known = try? JSONDecoder().decode(Store.self, from: data), known.schema == 1 else { return Store() }
        return known
    }
    /// Atomic replace; survives a kill right after the call (the page cache belongs to the kernel).
    private func save(_ new: Store) -> Bool {
        guard let store, let data = try? JSONEncoder().encode(new) else { return false }
        return store.write(data, record)
    }

    /// Called before the pack is loaded, and before a request longer than any that succeeded. False = let EMA speak.
    /// Also false when the marker cannot be written: without it a kill would repeat for ever.
    /// Every `true` with `armed` set has to be answered with one `leave`.
    func enter(_ pack: String, signature: String, units: Int, loading: Bool) -> (allowed: Bool, armed: Bool) {
        guard self.store != nil else { return (true, false) }     // no App Group, or no place to write: then more free memory is asked for
        lock.lock(); defer { lock.unlock() }
        var store = load(), entry = store.packs[pack] ?? Entry()
        if entry.signature != signature { entry = Entry(); entry.signature = signature }
        if let owner = entry.armedBy, owner == process ? !marked.contains(pack) : !isRunning(owner) || abs(now() - (entry.armedAt ?? 0)) > Self.longestStep {
            entry.deaths += 1
            entry.armedBy = nil; entry.armedAt = nil; entry.provenUnits = 0
            entry.blockedUntil = now() + Self.pauses[min(entry.deaths, Self.pauses.count) - 1]
            store.packs[pack] = entry
            _ = save(store)
        }
        // A clock that was set back must not lock the voice out for longer than its pause.
        if entry.blockedUntil > now(), entry.blockedUntil - now() <= Self.pauses.last! { return (false, false) }
        guard loading || units > entry.provenUnits else { return (true, false) }
        entry.armedBy = process; entry.armedAt = now()
        store.packs[pack] = entry
        guard save(store) else { return (false, false) }
        inside[pack, default: 0] += 1
        marked.insert(pack)
        return (true, true)
    }

    /// The dangerous step is over: spoken to the end, cancelled, or failed with an error the process survived.
    /// `units` is the length that was spoken; it is proven also when the listener moved on.
    func leave(_ pack: String, units: Int, spokenToEnd: Bool) {
        lock.lock(); defer { lock.unlock() }
        let others = max(0, (inside[pack] ?? 1) - 1)
        inside[pack] = others
        var store = load()
        guard var entry = store.packs[pack] else { return }
        // Another process may have taken the marker over; then it is not ours to remove.
        if others == 0, entry.armedBy == process { entry.armedBy = nil; entry.armedAt = nil }
        entry.provenUnits = max(entry.provenUnits, units)
        if spokenToEnd { entry.deaths = 0; entry.blockedUntil = 0 }
        store.packs[pack] = entry
        _ = save(store)
    }

    /// The listener has paused: no network runs, and iOS may end a process that waits. That must not look like a crash. `resting`
    /// false = it goes on. Only between `enter` and `leave` of an armed step, always in pairs.
    func rest(_ pack: String, resting: Bool) {
        lock.lock(); defer { lock.unlock() }
        inside[pack] = max(0, inside[pack, default: 0] + (resting ? -1 : 1))
        var store = load()
        guard var entry = store.packs[pack] else { return }
        if !resting { entry.armedBy = process; entry.armedAt = now() }
        else if inside[pack] == 0, entry.armedBy == process { entry.armedBy = nil; entry.armedAt = nil }
        store.packs[pack] = entry
        _ = save(store)
    }

    // MARK: Last voice

    /// Notes the voice the listener uses. Writes only when it changed.
    func remember(voice: String?) {
        guard self.store != nil else { return }
        lock.lock(); defer { lock.unlock() }
        if let known = rememberedVoice, known == voice { return }
        var store = load()
        if store.lastVoice != voice { store.lastVoice = voice; _ = save(store) }
        rememberedVoice = .some(voice)
    }
    var lastVoice: String? { lock.lock(); defer { lock.unlock() }; return load().lastVoice }
}

/// Files in the App Group that carry nothing personal. They stay readable and writable before the first unlock after a
/// restart: VoiceOver speaks on the lock screen, and a voice that cannot leave its marker is not used.
enum SharedFile {
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .noFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
