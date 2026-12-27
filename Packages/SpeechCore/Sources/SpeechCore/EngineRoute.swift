// SPDX-License-Identifier: Apache-2.0
import Foundation

/// How the app turns text into audio. The WebKit engine (ONNX Runtime Web in a Worker) is used wherever it works. The native
/// engine (EMANativeCore, the one behind the system voice) takes over where WebKit cannot run: Lockdown Mode, the background,
/// a web process that iOS keeps ending.
public enum EngineRoute: String, Sendable, Equatable { case web, native }

/// Whether the web views of this process have the WebAssembly that the web engine needs. Lockdown Mode removes it, and the device
/// restarts when Lockdown Mode changes, so one answer holds for the life of the process.
public enum WebAssemblySupport: Sendable, Equatable {
    /// Not asked yet, or the web view did not answer.
    case unknown
    case available, unavailable
}

/// Decides the route of the next request and whether a failed web request is repeated natively. Pure, so every rule is unit tested.
public struct EngineRoutePolicy: Sendable, Equatable {
    /// After this many web failures in a row the web engine is left alone for the rest of the app run: a listener should not wait
    /// for the same failure before every text.
    public static let failuresBeforeSuspension = 2

    public var webAssembly = WebAssemblySupport.unknown
    /// iOS suspends the web content process with the app; the native engine keeps working while audio plays.
    public var inBackground = false
    public private(set) var webFailuresInARow = 0
    public init() {}

    public var webIsSuspended: Bool { webFailuresInARow >= Self.failuresBeforeSuspension }
    public var route: EngineRoute { webAssembly == .unavailable || inBackground || webIsSuspended ? .native : .web }

    public mutating func webSucceeded() { webFailuresInARow = 0; webAssembly = .available }

    /// Records a failure of the web engine. Returns true when the same request should be repeated natively: every engine failure
    /// qualifies, but not a problem of the text itself, where the native engine would say the same.
    public mutating func webFailed(detail: String) -> Bool {
        guard !EngineFailureAdvice.isAboutTheText(detail) else { return false }
        if EngineFailureAdvice.kind(forDetail: detail) == .webAssemblyUnavailable { webAssembly = .unavailable }
        // A request cut off by the background says nothing about the engine.
        if !inBackground { webFailuresInARow += 1 }
        return true
    }
}

extension EngineFailureAdvice {
    /// Messages of App/Resources/EMA (worker.js, alt/*-worker.js, text-preparation.js) that blame the text. A test compares them
    /// with the scripts.
    static let textProblems = ["Metinde okunabilir Türkçe sözcük bulunamadı", "Invalid text (maximum 1000 user-visible characters)",
                               "Audio exceeds the 180 second memory limit", "Telaffuz kuralları metni çok uzattı"]
    public static func isAboutTheText(_ detail: String) -> Bool { textProblems.contains(where: detail.contains) }
}
