import Foundation
import Observation
import SyncForgeCore

/// The slice of the audio engine kyber. needs. `SyncForgeEngineAdapter` implements it on the real
/// engine; the self-test uses a fake.
@MainActor
public protocol EngineDriving: AnyObject {
    var outputDevices: [OutputDevice] { get }
    /// Whether routing is switched on (capture + renderers wanted).
    var isRunning: Bool { get }
    /// UIDs whose renderer is currently running.
    var activeOutputUIDs: Set<String> { get }
    var captureFailure: String? { get }
    /// Latest capture level in dBFS (-120 floor).
    var captureLevelDb: Float { get }
    /// Underrun total across running outputs (for the log).
    var underrunCount: UInt64 { get }

    var onChange: (() -> Void)? { get set }
    var onReconnected: ((String) -> Void)? { get set }
    var onEvent: ((String) -> Void)? { get set }

    /// Enables exactly the given outputs with their settings; every other output is disabled.
    func apply(outputs: [String: OutputConfig], mono: Bool)
    func setRunning(_ on: Bool)
    func setMasterMuted(_ muted: Bool)
    func startClicks(uids: Set<String>)
    func stopClicks()
    func shutdown()
}

/// Drives the vendored SyncForge engine. kyber. owns persistence, so the engine's own store is
/// in-memory and every output runs in manual delay mode with flat EQ.
@MainActor
public final class SyncForgeEngineAdapter: EngineDriving {
    public let engine: SyncEngine
    public var onChange: (() -> Void)?
    public var onReconnected: ((String) -> Void)?
    public var onEvent: ((String) -> Void)?
    private var loggedEventCount = 0

    public init() {
        engine = SyncEngine(devices: AudioDeviceManager(), store: ProfileStore(fileURL: nil))
        engine.updateSettings {
            $0.engineEnabled = false
            $0.maxDelayMs = Double(DeviceMemory.maxDelayMs)   // ring holds 1 s of delay plus headroom
            $0.linkSystemVolume = false                        // FR-29 deferred: volume keys don't scale outputs
            $0.masterVolume = 1
            $0.masterMuted = false
            $0.reconnectFadeInSeconds = 2                      // FR-21
            $0.autoBaseLatency = true
            $0.liveSyncEnabled = false
            $0.systemDSP = .flat
            $0.roomCorrection = []
        }
        engine.onOutputReconnected = { [weak self] uid in self?.onReconnected?(uid) }
        observe()
    }

    public var outputDevices: [OutputDevice] {
        engine.devices.outputDevices
            .filter { !$0.isSyncForgePrivate && $0.transport != .virtual && $0.transport != .aggregate }
            .map { OutputDevice(uid: $0.uid, name: $0.name, isAlive: $0.isAlive,
                                sampleRate: $0.nominalSampleRate, isBluetooth: $0.transport.isBluetooth) }
    }

    public var isRunning: Bool { engine.isEnabled }
    public var activeOutputUIDs: Set<String> { Set(engine.activeOutputUIDs.filter { engine.renderer(for: $0)?.isRunning == true }) }

    public var captureFailure: String? {
        if case .failed(let message) = engine.captureStatus { return message }
        return nil
    }

    public var captureLevelDb: Float { engine.captureLevelDbRaw }
    public var underrunCount: UInt64 { engine.meters.values.reduce(0) { $0 + $1.underruns } }

    public func apply(outputs: [String: OutputConfig], mono: Bool) {
        for uid in engine.store.profiles.keys {
            guard let before = engine.store.profile(uid: uid) else { continue }
            var after = before
            if let cfg = outputs[uid] {
                after.enabled = true
                after.volume = cfg.volume
                after.muted = cfg.muted
                after.delayMode = .manual
                after.manualDelayMs = Double(cfg.delayMs)
                after.channelMode = mono ? .mono : .stereo
                after.dsp = .flat
                after.useSystemEQ = false
                after.correctionEnabled = false
                after.levelTrimDb = 0
            } else {
                after.enabled = false
            }
            if after != before { engine.updateProfile(uid) { $0 = after } }
        }
    }

    public func setRunning(_ on: Bool) {
        if !on { engine.stopSyncClicks() }
        engine.setEnabled(on)
    }

    public func setMasterMuted(_ muted: Bool) {
        engine.updateSettings { $0.masterMuted = muted }
    }

    public func startClicks(uids: Set<String>) {
        engine.startSyncClicks(only: uids, interval: 0.5, muteProgram: true)   // FR-16
    }

    public func stopClicks() { engine.stopSyncClicks() }

    public func shutdown() { engine.shutdown() }

    private func observe() {
        withObservationTracking {
            _ = engine.outputs
            _ = engine.captureStatus
            _ = engine.events.count
            _ = engine.devices.outputDevices
        } onChange: { [ref = WeakAdapter(self)] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self = ref.value else { return }
                    self.forwardEvents()
                    self.onChange?()
                    self.observe()
                }
            }
        }
    }

    private func forwardEvents() {
        let events = engine.events
        if events.count < loggedEventCount { loggedEventCount = 0 }  // engine trims at 200
        for event in events.dropFirst(loggedEventCount) { onEvent?(event.message) }
        loggedEventCount = events.count
    }
}

/// Sendable weak reference for observation callbacks, which may fire off the main actor.
private final class WeakAdapter: @unchecked Sendable {
    weak var value: SyncForgeEngineAdapter?
    init(_ value: SyncForgeEngineAdapter) { self.value = value }
}
