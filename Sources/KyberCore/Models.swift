import Foundation

/// The two output slots. A is drawn in cobalt, B in orange.
public enum Side: String, Codable, CaseIterable, Sendable {
    case a, b
    public var other: Side { self == .a ? .b : .a }
    public var letter: String { rawValue }
}

public enum ChannelChoice: String, Codable, CaseIterable, Sendable {
    case stereo, mono
}

/// Per-device settings, remembered by Core Audio UID (FR-26).
public struct DeviceMemory: Codable, Equatable, Sendable {
    public static let defaultVolume = 0.25       // FR-10: new devices start at 25 %
    public static let maxDelayMs = 1000          // FR-13

    public var lastKnownName: String
    public var volume: Double = DeviceMemory.defaultVolume
    public var muted = false
    public var delayMs: Int = 0

    public init(lastKnownName: String) {
        self.lastKnownName = lastKnownName
    }

    public func sanitized() -> DeviceMemory {
        var m = self
        m.volume = min(max(volume.isFinite ? volume : DeviceMemory.defaultVolume, 0), 1)
        m.delayMs = min(max(delayMs, 0), DeviceMemory.maxDelayMs)
        return m
    }
}

/// Everything kyber. persists. Stored in UserDefaults under the app's bundle ID.
public struct KyberSettings: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public var schemaVersion = KyberSettings.currentSchema
    public var outputA: String?
    public var outputB: String?
    public var channelMode: ChannelChoice = .stereo
    public var devices: [String: DeviceMemory] = [:]

    public init() {}

    public func uid(for side: Side) -> String? { side == .a ? outputA : outputB }

    public mutating func setUID(_ uid: String?, for side: Side) {
        if side == .a { outputA = uid } else { outputB = uid }
    }

    public func memory(for side: Side) -> DeviceMemory? {
        uid(for: side).flatMap { devices[$0] }
    }

    public func sanitized() -> KyberSettings {
        var s = self
        s.schemaVersion = KyberSettings.currentSchema
        s.devices = devices.mapValues { $0.sanitized() }
        if s.outputA != nil, s.outputA == s.outputB { s.outputB = nil }  // FR-2: never the same device twice
        return s
    }
}

/// A connected (or remembered) audio output as the interface sees it.
public struct OutputDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var isAlive: Bool
    public var sampleRate: Double
    public var isBluetooth: Bool

    public init(uid: String, name: String, isAlive: Bool, sampleRate: Double, isBluetooth: Bool) {
        self.uid = uid
        self.name = name
        self.isAlive = isAlive
        self.sampleRate = sampleRate
        self.isBluetooth = isBluetooth
    }

    public var sampleRateLabel: String {
        guard sampleRate > 0 else { return "" }
        let k = sampleRate / 1000
        return k == k.rounded() ? String(format: "%.0f kHz", k) : String(format: "%.1f kHz", k)
    }
}

public enum StopReason: Equatable, Sendable {
    case user, sleep, bothLost, captureFailed
}

public enum KyberError: Error, Equatable, Sendable {
    case notReady(String)
    case sameDevice
    case exclusionFailed
    case outputFailed(String)
    case captureFailed(String)
    case permissionBlocked

    /// Short, user-facing text (lowercase house style).
    public var message: String {
        switch self {
        case .notReady(let why): return why
        case .sameDevice: return "pick two different speakers"
        case .exclusionFailed: return "couldn't keep kyber. out of the capture"
        case .outputFailed(let name): return "\(name) didn't start"
        case .captureFailed: return "system audio capture stopped"
        case .permissionBlocked: return "allow system audio"
        }
    }
}

/// What the app is doing right now (FR-19).
public enum RoutingState: Equatable, Sendable {
    case stopped(StopReason?)
    case playing
    case degraded(lost: Side)
    case test(secondsLeft: Int)
    case error(KyberError)

    public var isRouting: Bool {
        switch self {
        case .playing, .degraded, .test: return true
        case .stopped, .error: return false
        }
    }
}

/// Engine-facing settings for one selected output.
public struct OutputConfig: Equatable, Sendable {
    public var volume: Double
    public var muted: Bool
    public var delayMs: Int
    public init(volume: Double, muted: Bool, delayMs: Int) {
        self.volume = volume
        self.muted = muted
        self.delayMs = delayMs
    }
}
