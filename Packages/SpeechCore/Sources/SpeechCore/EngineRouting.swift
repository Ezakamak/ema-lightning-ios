// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Which inference path speaks a request. Pure decisions, no WebKit, no models: everything here is unit-tested on Linux.
public enum SpeechBackend: String, Sendable, CaseIterable {
    /// Bundled ONNX Runtime Web in the attached web view. The default wherever WebAssembly exists.
    case webAssembly
    /// Converted Enpe packages (iOS 18, only when present on the device).
    case coreML
    /// EMANativeCore: the same models on the native ONNX Runtime. Needs neither WebKit nor the loopback server.
    case native
}
public enum SpeechVoiceFamily: String, Sendable, CaseIterable {
    case ema, enpe, antalia, yazgi, studio, okur, ahenk, seda, neo
    /// Voices without a web path: too large for the web content process (Yazgı, Enpe Studio) or added when the native engine already spoke everywhere.
    public var isNativeOnly: Bool { ![.ema, .enpe, .antalia].contains(self) }
}

/// What the web view itself answered. `WKWebpagePreferences.isLockdownModeEnabled` is not enough: since iOS 17.4 WebAssembly
/// can be missing although the app is excluded from Lockdown Mode (WebKit bug 273824).
public enum WebAssemblySupport: String, Sendable { case available, missing, unanswered }

public struct EngineRoutingFacts: Equatable, Sendable {
    public var family: SpeechVoiceFamily
    public var webAssembly: WebAssemblySupport
    /// The converted Core ML packages can be used now (present, supported system, not suspended).
    public var coreMLReady: Bool
    /// The model files the native engine needs are present.
    public var nativeReady: Bool
    /// The web path failed recently in a way that would only cost time again (see `EngineHealth`).
    public var webSuspended: Bool
    /// iOS suspends the web content process with the screen; the native engine goes on while audio plays.
    public var inBackground: Bool
    public init(family: SpeechVoiceFamily, webAssembly: WebAssemblySupport, coreMLReady: Bool = false, nativeReady: Bool = true, webSuspended: Bool = false, inBackground: Bool = false) {
        self.family = family; self.webAssembly = webAssembly; self.coreMLReady = coreMLReady; self.nativeReady = nativeReady; self.webSuspended = webSuspended
        self.inBackground = inBackground
    }
}

public enum EngineFailureCategory: String, Sendable, CaseIterable {
    // The same on every path: trying another one cannot help.
    case cancelled, invalidText, voiceNotInstalled, playback
    // Web view path.
    case webAssemblyMissing, webContentTerminated, localConnection, webStalled, webRuntime, webViewUnavailable
    /// The app left the screen in the middle of a render. Says nothing about the engine.
    case background
    case coreML
    // Native path.
    case nativeFiles, nativeMemory, nativeRuntime
    case silentOutput, audioTooLong, unknown

    public var mayTryAnotherBackend: Bool {
        switch self {
        case .cancelled, .invalidText, .voiceNotInstalled, .playback: return false
        default: return true
        }
    }
}

public enum EngineRouting {
    /// Backends in the order they are tried; empty only when the voice cannot be spoken at all.
    public static func routes(_ f: EngineRoutingFacts) -> [SpeechBackend] {
        if f.family.isNativeOnly { return f.nativeReady ? [.native] : [] }
        var routes: [SpeechBackend] = []
        if f.family == .enpe, f.coreMLReady { routes.append(.coreML) }
        if f.webAssembly == .available, !f.webSuspended, !f.inBackground { routes.append(.webAssembly) }
        if f.nativeReady { routes.append(.native) }
        // Not proven missing: still better than an error when native is not available or fails.
        if f.webAssembly != .missing, !routes.contains(.webAssembly) { routes.append(.webAssembly) }
        return routes
    }

    /// The backend to try after `failed`, or nil when the failure must be shown. `failed` must be a member of `routes`.
    public static func next(after failed: SpeechBackend, category: EngineFailureCategory, routes: [SpeechBackend]) -> SpeechBackend? {
        guard category.mayTryAnotherBackend, let index = routes.firstIndex(of: failed) else { return nil }
        return routes[(index + 1)...].first { !(category == .webAssemblyMissing && $0 == .webAssembly) }
    }
}

/// Remembers failures of one app run so that a broken path costs its time limit once, not on every request.
public struct EngineHealth: Equatable, Sendable {
    public private(set) var webFailures = 0
    public private(set) var webSuspended = false
    /// Set when a page that had passed the probe still reported no WebAssembly: the cached answer is wrong.
    public private(set) var probeIsStale = false
    public init() {}

    public mutating func failed(_ backend: SpeechBackend, _ category: EngineFailureCategory) {
        guard backend == .webAssembly, category.mayTryAnotherBackend, category != .background else { return }
        webFailures += 1
        switch category {
        case .webAssemblyMissing: probeIsStale = true; webSuspended = true
        // Each of these costs the user a time limit, or the system just took the memory away.
        case .webContentTerminated, .localConnection, .webStalled, .webViewUnavailable: webSuspended = true
        default: if webFailures >= 2 { webSuspended = true }
        }
    }
    public mutating func succeeded(_ backend: SpeechBackend) { if backend == .webAssembly { webFailures = 0; webSuspended = false } }
    /// The app came back to the foreground, or the user chose to try again: the web path gets a new chance and is probed again.
    public mutating func reset() { self = EngineHealth(); probeIsStale = true }
    public mutating func probed() { probeIsStale = false }
}
