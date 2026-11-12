import CoreAudio
import Foundation

/// The volume macOS keeps for each output device, separate from kyber.'s own slider. kyber.'s
/// gain is applied before it, so a speaker left low here stays quiet at any kyber. setting.
/// When the speaker isn't the Mac's default output, the volume keys don't reach it.
@MainActor
public protocol DeviceVolumeControlling: AnyObject {
    /// 0...1, or 0 when the device is muted. Nil when the device has no volume control.
    func hardwareVolume(uid: String) -> Double?
    /// Sets the device volume and unmutes it.
    func setHardwareVolume(uid: String, to volume: Double)
}

@MainActor
public final class SystemDeviceVolume: DeviceVolumeControlling {
    public init() {}

    public func hardwareVolume(uid: String) -> Double? {
        guard let id = deviceID(uid) else { return nil }
        if let muted: UInt32 = read(id, kAudioDevicePropertyMute, kAudioObjectPropertyElementMain), muted != 0 { return 0 }
        if let main: Float32 = read(id, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain) {
            return Double(main)
        }
        let channels: [Float32] = [1, 2].compactMap { read(id, kAudioDevicePropertyVolumeScalar, $0) }
        guard !channels.isEmpty else { return nil }
        return Double(channels.max()!)
    }

    public func setHardwareVolume(uid: String, to volume: Double) {
        guard let id = deviceID(uid) else { return }
        _ = write(id, kAudioDevicePropertyMute, kAudioObjectPropertyElementMain, UInt32(0))
        let v = Float32(min(max(volume, 0), 1))
        if !write(id, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain, v) {
            for channel: UInt32 in [1, 2] { _ = write(id, kAudioDevicePropertyVolumeScalar, channel, v) }
        }
    }

    private func deviceID(_ uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { p in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), p, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private func address(_ selector: AudioObjectPropertySelector, _ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ element: UInt32) -> T? {
        var a = address(selector, element)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }

    @discardableResult
    private func write<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ element: UInt32, _ value: T) -> Bool {
        var a = address(selector, element)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &settable) == noErr,
              settable.boolValue else { return false }
        var v = value
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }
}
