import Foundation

/// Output slots, at most four. a is cobalt, b orange, c magenta, d teal.
public enum Side: String, Codable, CaseIterable, Sendable, Comparable {
    case a, b, c, d
    public var letter: String { rawValue }
    public var index: Int { Side.allCases.firstIndex(of: self)! }
    public static func < (l: Side, r: Side) -> Bool { l.index < r.index }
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
    /// The device's lag from its last sync, in ms, per method ("tap", "mic"). Tap lags include the
    /// listener's reaction time and mic lags the microphone's own delay, so only lags measured the
    /// same way can be compared.
    public var lags: [String: Double] = [:]
    /// A name the listener gave the device ("kitchen"), shown instead of its system name.
    public var nickname: String?

    public init(lastKnownName: String) {
        self.lastKnownName = lastKnownName
    }

    public func lag(_ method: SyncMethod) -> Double? { lags[method.rawValue] }

    public func sanitized() -> DeviceMemory {
        var m = self
        m.volume = min(max(volume.isFinite ? volume : DeviceMemory.defaultVolume, 0), 1)
        m.delayMs = min(max(delayMs, 0), DeviceMemory.maxDelayMs)
        m.lags = lags.filter { SyncMethod(rawValue: $0.key) != nil && $0.value.isFinite && $0.value >= 0 && $0.value < 5000 }
        m.nickname = DeviceMemory.cleanName(nickname)
        return m
    }

    /// The name to show: the nickname when there is one.
    public var displayName: String { nickname ?? lastKnownName }

    /// Trimmed, at most 40 characters, nil when empty.
    public static func cleanName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(40))
    }

    private enum CodingKeys: String, CodingKey { case lastKnownName, volume, muted, delayMs, lags, nickname }

    public init(from decoder: Decoder) throws {   // fields added later default when missing
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastKnownName = try c.decode(String.self, forKey: .lastKnownName)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? DeviceMemory.defaultVolume
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        delayMs = try c.decodeIfPresent(Int.self, forKey: .delayMs) ?? 0
        lags = try c.decodeIfPresent([String: Double].self, forKey: .lags) ?? [:]
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname)
    }
}

/// Everything kyber. persists. Stored in UserDefaults under the app's bundle ID.
public struct KyberSettings: Codable, Equatable, Sendable {
    public static let currentSchema = 2
    public static let minSlots = 2
    public static let maxSlots = Side.allCases.count

    public var schemaVersion = KyberSettings.currentSchema
    /// One entry per slot, a first. Always 2...4 entries; nil means no device chosen.
    public var slots: [String?] = [nil, nil]
    public var channelMode: ChannelChoice = .stereo
    public var devices: [String: DeviceMemory] = [:]
    /// Named device combinations the listener saved (FR-37).
    public var setups: [Setup] = []

    public init() {}

    /// The slots in use, in order.
    public var sides: [Side] { Array(Side.allCases.prefix(slots.count)) }

    public func uid(for side: Side) -> String? { side.index < slots.count ? slots[side.index] : nil }

    public mutating func setUID(_ uid: String?, for side: Side) {
        guard side.index < slots.count else { return }
        slots[side.index] = uid
    }

    public func side(of uid: String) -> Side? { sides.first { self.uid(for: $0) == uid } }

    public func memory(for side: Side) -> DeviceMemory? {
        uid(for: side).flatMap { devices[$0] }
    }

    public var canAddSlot: Bool { slots.count < KyberSettings.maxSlots }
    public var canRemoveSlot: Bool { slots.count > KyberSettings.minSlots }

    public func sanitized() -> KyberSettings {
        var s = self
        s.schemaVersion = KyberSettings.currentSchema
        s.devices = devices.mapValues { $0.sanitized() }
        var seen = Set<String>()
        s.slots = Array(slots.prefix(KyberSettings.maxSlots)).map { uid in   // FR-2: never the same device twice
            guard let uid, seen.insert(uid).inserted else { return nil }
            return uid
        }
        while s.slots.count < KyberSettings.minSlots { s.slots.append(nil) }
        var names = Set<String>()
        s.setups = setups.compactMap { $0.sanitized() }.filter { names.insert($0.name.lowercased()).inserted }
        return s
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, slots, outputA, outputB, channelMode, devices, setups
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        if let slots = try c.decodeIfPresent([String?].self, forKey: .slots) {
            self.slots = slots
        } else {   // schema 1 stored two named outputs
            slots = [try c.decodeIfPresent(String.self, forKey: .outputA),
                     try c.decodeIfPresent(String.self, forKey: .outputB)]
        }
        channelMode = try c.decodeIfPresent(ChannelChoice.self, forKey: .channelMode) ?? .stereo
        devices = try c.decodeIfPresent([String: DeviceMemory].self, forKey: .devices) ?? [:]
        setups = try c.decodeIfPresent([Setup].self, forKey: .setups) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(slots, forKey: .slots)
        try c.encode(channelMode, forKey: .channelMode)
        try c.encode(devices, forKey: .devices)
        try c.encode(setups, forKey: .setups)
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
    case user, sleep, allLost, captureFailed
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
        case .sameDevice: return "pick a different speaker for each slot"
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
    case degraded(lost: [Side])
    case syncing
    case test(secondsLeft: Int)
    case error(KyberError)

    public var isRouting: Bool {
        switch self {
        case .playing, .degraded, .test, .syncing: return true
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
