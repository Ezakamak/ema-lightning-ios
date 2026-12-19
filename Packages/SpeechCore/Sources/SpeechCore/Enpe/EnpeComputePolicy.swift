// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Which Apple compute units Core ML may use for the optional Enpe voices (mirrors `MLComputeUnits`, but pure Swift so the
/// decision logic below is testable on Linux).
public enum EnpeComputeUnits: String, CaseIterable, Codable, Sendable {
    case cpuOnly, cpuAndGPU, cpuAndNeuralEngine, all

    /// Does this choice allow the GPU? (Apple forbids GPU work for apps in the background.)
    public var usesGPU: Bool { self == .cpuAndGPU || self == .all }
}

public enum EnpeThermalLevel: Int, Comparable, Codable, Sendable {
    case nominal = 0, fair, serious, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The device state that may lower the compute choice. Collected by the app (`ProcessInfo`, app state, memory warnings).
public struct EnpeConditions: Equatable, Sendable {
    public var thermal: EnpeThermalLevel
    public var lowPowerMode: Bool
    public var inBackground: Bool
    public init(thermal: EnpeThermalLevel = .nominal, lowPowerMode: Bool = false, inBackground: Bool = false) {
        self.thermal = thermal; self.lowPowerMode = lowPowerMode; self.inBackground = inBackground
    }
}

public struct EnpeComputeDecision: Equatable, Sendable {
    public let units: EnpeComputeUnits
    /// Turkish, user-facing reason when `units` differs from what was requested; nil otherwise.
    public let reason: String?
    /// True when rendering should wait (critical thermal state): the caller keeps what is already rendered and retries later.
    public let shouldDefer: Bool
}

public enum EnpeComputePolicy {
    /// What "Otomatik" means before any measurement exists on this device: the option that cannot need a long on-device
    /// specialisation step and cannot touch the GPU. (A measurement on the device replaces it, see `EnpeBenchmarkRecord`.)
    public static let safeDefault: EnpeComputeUnits = .cpuOnly

    /// Lowers the requested compute units for the current device state. Never raises them.
    public static func effective(requested: EnpeComputeUnits, conditions: EnpeConditions) -> EnpeComputeDecision {
        var units = requested
        var reason: String?
        func lower(to target: EnpeComputeUnits, _ why: String) {
            guard rank(target) < rank(units) else { return }
            units = target; reason = reason ?? why
        }
        switch conditions.thermal {
        case .nominal: break
        case .fair: dropGPU(&units, &reason, "Cihaz ısındı: GPU kullanılmıyor.")
        case .serious, .critical: lower(to: .cpuOnly, "Cihaz çok ısındı: yalnız CPU kullanılıyor.")
        }
        if conditions.lowPowerMode { dropGPU(&units, &reason, "Düşük güç modu: GPU kullanılmıyor.") }
        if conditions.inBackground { dropGPU(&units, &reason, "Uygulama arka planda: GPU kullanılamaz.") }
        return EnpeComputeDecision(units: units, reason: reason, shouldDefer: conditions.thermal == .critical)
    }

    private static func dropGPU(_ units: inout EnpeComputeUnits, _ reason: inout String?, _ why: String) {
        switch units {
        case .all: units = .cpuAndNeuralEngine; reason = reason ?? why
        case .cpuAndGPU: units = .cpuOnly; reason = reason ?? why
        case .cpuAndNeuralEngine, .cpuOnly: break
        }
    }
    /// Cost order used only to make sure the policy lowers and never raises: GPU-using choices are the heaviest.
    private static func rank(_ units: EnpeComputeUnits) -> Int {
        switch units { case .cpuOnly: return 0; case .cpuAndNeuralEngine: return 1; case .all: return 2; case .cpuAndGPU: return 3 }
    }

    /// The compute choice "Otomatik" resolves to: the winner of this device's own measurement when a valid record exists, otherwise `safeDefault`.
    /// `demoted` holds choices that were slow to load again on later app starts (see `slowLoadStrikesToDemote`); they are never picked automatically.
    public static func resolveAutomatic(record: EnpeBenchmarkRecord?, osBuild: String, modelFingerprint: String,
                                        demoted: Set<EnpeComputeUnits> = []) -> EnpeComputeUnits {
        guard let record, record.isValid(osBuild: osBuild, modelFingerprint: modelFingerprint),
              let winner = record.winner(excluding: demoted) else { return safeDefault }
        return winner
    }

    /// A model load that takes longer than this on a *later* app start (not the first-ever one) means the system did not keep its
    /// compiled form. The number is a conservative guard, not a measurement.
    public static let slowLoadSeconds = 8.0
    /// How many such later starts demote a choice for "Otomatik".
    public static let slowLoadStrikesToDemote = 2
}

/// One micro-benchmark outcome for one compute choice on this device (nothing here is a CI or simulator number: the app records it on the device).
public struct EnpeBenchmarkResult: Codable, Equatable, Sendable {
    public var units: EnpeComputeUnits
    /// Wall seconds of the first run (includes model loading / on-device compilation); nil when the run failed.
    public var firstRunSeconds: Double?
    /// Wall seconds of the second run (steady state); nil when the run failed.
    public var steadySeconds: Double?
    public var audioSeconds: Double?
    /// Short failure description (no user text) when this choice could not run.
    public var failure: String?
    public init(units: EnpeComputeUnits, firstRunSeconds: Double? = nil, steadySeconds: Double? = nil, audioSeconds: Double? = nil, failure: String? = nil) {
        self.units = units; self.firstRunSeconds = firstRunSeconds; self.steadySeconds = steadySeconds; self.audioSeconds = audioSeconds; self.failure = failure
    }
    /// Seconds of audio produced per second of work in the steady state (higher is faster).
    public var realtimeFactor: Double? {
        guard failure == nil, let steady = steadySeconds, steady > 0, let audio = audioSeconds, audio > 0 else { return nil }
        return audio / steady
    }
}

/// The stored first-use measurement. Valid only for the OS build and model files it was recorded with.
public struct EnpeBenchmarkRecord: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public var schema: Int = EnpeBenchmarkRecord.schemaVersion
    public var osBuild: String
    public var modelFingerprint: String
    public var recordedAt: Date
    public var results: [EnpeBenchmarkResult]
    public init(osBuild: String, modelFingerprint: String, recordedAt: Date, results: [EnpeBenchmarkResult]) {
        self.osBuild = osBuild; self.modelFingerprint = modelFingerprint; self.recordedAt = recordedAt; self.results = results
    }

    public func isValid(osBuild: String, modelFingerprint: String) -> Bool {
        schema == Self.schemaVersion && self.osBuild == osBuild && self.modelFingerprint == modelFingerprint && winner() != nil
    }

    /// Tie margin: choices within this fraction of the best steady-state speed count as equal, and the more power-efficient one wins.
    public static let tieMargin = 0.10
    /// Preference among equals: Neural Engine is the most power-efficient, the GPU the least.
    private static let efficiency: [EnpeComputeUnits] = [.cpuAndNeuralEngine, .all, .cpuOnly, .cpuAndGPU]

    /// The fastest choice that actually ran; near-ties go to the most power-efficient. Never returns a choice that failed.
    public func winner(excluding excluded: Set<EnpeComputeUnits> = []) -> EnpeComputeUnits? {
        let ran = results.compactMap { result in result.realtimeFactor.map { (result.units, $0) } }.filter { !excluded.contains($0.0) }
        guard let best = ran.map(\.1).max() else { return nil }
        let eligible = ran.filter { $0.1 >= best * (1 - Self.tieMargin) }
        return eligible.min { Self.efficiency.firstIndex(of: $0.0)! < Self.efficiency.firstIndex(of: $1.0)! }?.0
    }
}
