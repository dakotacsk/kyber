import CoreAudio
import Foundation

/// Questions about Core Audio client processes, behind a protocol so tests can fake them.
@MainActor
public protocol ProcessProbing: AnyObject {
    /// FR-9: whether Core Audio knows kyber.'s own process, so it can be excluded from the tap.
    func ownProcessObjectExists() -> Bool
    /// FR-24: whether any other process is currently playing audio.
    func otherProcessIsPlaying() -> Bool
}

@MainActor
public final class SystemProcessProbe: ProcessProbing {
    public init() {}

    public func ownProcessObjectExists() -> Bool {
        processObject(for: getpid()) != nil
    }

    public func otherProcessIsPlaying() -> Bool {
        let me = getpid()
        for object in processObjects() {
            guard let pid: pid_t = read(object, kAudioProcessPropertyPID), pid != me else { continue }
            if let running: UInt32 = read(object, kAudioProcessPropertyIsRunningOutput), running != 0 { return true }
        }
        return false
    }

    private func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var p = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &p, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.pointee
    }
}
