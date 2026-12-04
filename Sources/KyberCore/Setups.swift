import Foundation

/// A named combination of devices the listener saved, such as "living room" or "tv + hearing aids":
/// which device sits in each slot, stereo or mono, and each device's volume, mute and delay (FR-37).
public struct Setup: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Device UID per slot, a first. 2...4 entries, all chosen and distinct.
    public var slots: [String]
    public var channelMode: ChannelChoice
    /// Each slot's device as it was saved, by UID.
    public var devices: [String: SetupDevice]

    public init(id: UUID = UUID(), name: String, slots: [String], channelMode: ChannelChoice,
                devices: [String: SetupDevice]) {
        self.id = id
        self.name = name
        self.slots = slots
        self.channelMode = channelMode
        self.devices = devices
    }

    /// Nil when it can't be used: no name, fewer than two devices, or a device twice.
    public func sanitized() -> Setup? {
        guard let clean = DeviceMemory.cleanName(name) else { return nil }
        var seen = Set<String>()
        let unique = Array(slots.prefix(KyberSettings.maxSlots)).filter { seen.insert($0).inserted }
        guard unique.count == slots.count, unique.count >= KyberSettings.minSlots else { return nil }
        var s = self
        s.name = clean
        s.devices = Dictionary(uniqueKeysWithValues: unique.map { uid in
            (uid, (devices[uid] ?? SetupDevice(name: uid)).sanitized())
        })
        return s
    }
}

/// One device's settings inside a setup.
public struct SetupDevice: Codable, Equatable, Sendable {
    /// The device's name when it was saved, for showing the setup while the device is away.
    public var name: String
    public var volume: Double = DeviceMemory.defaultVolume
    public var muted = false
    public var delayMs = 0

    public init(name: String, volume: Double = DeviceMemory.defaultVolume, muted: Bool = false, delayMs: Int = 0) {
        self.name = name
        self.volume = volume
        self.muted = muted
        self.delayMs = delayMs
    }

    public func sanitized() -> SetupDevice {
        var d = self
        d.volume = min(max(volume.isFinite ? volume : DeviceMemory.defaultVolume, 0), 1)
        d.delayMs = min(max(delayMs, 0), DeviceMemory.maxDelayMs)
        return d
    }
}

public enum SetupError: Error, Equatable, Sendable {
    case noName
    case nameTaken
    case incomplete
    case deviceInUse(Side)

    /// Short, user-facing text (lowercase house style).
    public var message: String {
        switch self {
        case .noName: return "give it a name"
        case .nameTaken: return "that name is taken"
        case .incomplete: return "choose a speaker for every slot first"
        case .deviceInUse(let side): return "in use as \(side.letter)"
        }
    }
}

/// A remembered device as the device manager shows it.
public struct DeviceProfile: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public var uid: String
    public var memory: DeviceMemory
    /// The device's system name now, when it's connected.
    public var systemName: String
    public var isConnected: Bool
    /// The slot it's in, if any.
    public var side: Side?
    /// Names of the setups that use it.
    public var setups: [String]

    public var name: String { memory.displayName }
}
