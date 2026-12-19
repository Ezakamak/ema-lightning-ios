// SPDX-License-Identifier: Apache-2.0
import Foundation
import UIKit
import SpeechCore

/// OS build string (for example "23A344"), part of the compiled-model cache name: a system update may change Core ML's compiled format.
enum EnpeSystem {
    static let osBuild: String = {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return ProcessInfo.processInfo.operatingSystemVersionString }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return ProcessInfo.processInfo.operatingSystemVersionString }
        return String(cString: buffer)
    }()
}

/// Reads the device state that may lower the Core ML compute choice: thermal state, low-power mode, background, memory warnings.
/// Thread-safe so the render actor can read it. Call `start()` once on the main actor.
final class EnpeRuntimeMonitor: @unchecked Sendable {
    static let shared = EnpeRuntimeMonitor()
    private let lock = NSLock()
    private var background = false
    private var warnings = 0
    private var started = false
    private var tokens: [NSObjectProtocol] = []

    var memoryWarningCount: Int { lock.lock(); defer { lock.unlock() }; return warnings }

    /// Tests set this to simulate heat, low-power mode or the background; nil in production.
    var testOverride: EnpeConditions? {
        get { lock.lock(); defer { lock.unlock() }; return _override }
        set { lock.lock(); _override = newValue; lock.unlock() }
    }
    private var _override: EnpeConditions?

    func conditions() -> EnpeConditions {
        lock.lock(); let inBackground = background; let forced = _override; lock.unlock()
        if let forced { return forced }
        let thermal: EnpeThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .fair
        }
        return EnpeConditions(thermal: thermal, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, inBackground: inBackground)
    }

    @MainActor func start() {
        guard !started else { return }
        started = true
        background = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        func set(_ value: Bool) { lock.lock(); background = value; lock.unlock() }
        tokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in set(true) })
        tokens.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in set(false) })
        tokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in set(false) })
        tokens.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.warnings += 1; self.lock.unlock()
        })
    }
}

/// What the app remembers about Core ML on this device: the first-use measurement and choices that were slow to load again.
/// Nothing here contains text; all of it can be reset from Settings.
struct EnpePreferences {
    private let defaults: UserDefaults
    private static let recordKey = "enpe.benchmarkRecord.v1", slowKey = "enpe.slowLoadStrikes.v1", prewarmKey = "enpe.prewarm.v1", calibrationKey = "enpe.autoCalibration.v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var record: EnpeBenchmarkRecord? {
        get {
            guard let data = defaults.data(forKey: Self.recordKey) else { return nil }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(EnpeBenchmarkRecord.self, from: data)
        }
        nonmutating set {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            if let newValue, let data = try? encoder.encode(newValue) { defaults.set(data, forKey: Self.recordKey) } else { defaults.removeObject(forKey: Self.recordKey) }
        }
    }
    private var strikes: [String: Int] {
        get { (defaults.dictionary(forKey: Self.slowKey) as? [String: Int]) ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: Self.slowKey) }
    }
    /// Counts one more app start on which loading `units` was slow although it should have been cached.
    func addSlowLoadStrike(_ units: EnpeComputeUnits) { var all = strikes; all[units.rawValue, default: 0] += 1; strikes = all }
    var demotedUnits: Set<EnpeComputeUnits> {
        Set(strikes.compactMap { key, count in count >= EnpeComputePolicy.slowLoadStrikesToDemote ? EnpeComputeUnits(rawValue: key) : nil })
    }
    /// Warm up the networks in the background when an Enpe voice is chosen. On by default; never at app launch.
    var prewarmEnabled: Bool {
        get { defaults.object(forKey: Self.prewarmKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.prewarmKey) }
    }
    /// Run the one-time background measurement that decides what "Otomatik" means on this device.
    var autoCalibrationEnabled: Bool {
        get { defaults.object(forKey: Self.calibrationKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.calibrationKey) }
    }
    func resetMeasurements() { defaults.removeObject(forKey: Self.recordKey); defaults.removeObject(forKey: Self.slowKey) }
}
