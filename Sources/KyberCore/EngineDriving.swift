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

    // MARK: Sync

    /// Plays one click on `uid` about `seconds` from now, at `gain` (linear), ignoring mute.
    /// Nil when that output isn't running.
    func scheduleClick(uid: String, after seconds: Double, gain: Float) -> ScheduledClick?
    /// Silences the captured program (used while sync clicks or chirps play).
    func setProgramMuted(_ muted: Bool)
    /// Monotonic host clock, and the milliseconds between two of its readings.
    func hostNow() -> UInt64
    func milliseconds(from: UInt64, to: UInt64) -> Double
    /// Measures each output's acoustic latency with the Mac's microphone, beyond the delay kyber.
    /// applies. Calls `progress` with short status text and `completion` once, on the main actor.
    func measureWithMicrophone(uids: [String], progress: @escaping (String) -> Void,
                               completion: @escaping (MicMeasurement) -> Void)
    func cancelMicrophoneMeasurement()
}

/// A click placed on the program timeline, and the delay its output adds before playing it.
public struct ScheduledClick: Equatable, Sendable {
    public var host: UInt64
    public var outputDelayMs: Double
    public init(host: UInt64, outputDelayMs: Double) {
        self.host = host
        self.outputDelayMs = outputDelayMs
    }
}

public struct MicMeasurement: Equatable, Sendable {
    /// Latency per output UID in milliseconds.
    public var latencies: [String: Double] = [:]
    /// Why an output couldn't be measured, per UID.
    public var failures: [String: String] = [:]
    /// Set when the whole measurement failed (no microphone, permission denied, cancelled).
    public var error: String?
    public init(latencies: [String: Double] = [:], failures: [String: String] = [:], error: String? = nil) {
        self.latencies = latencies
        self.failures = failures
        self.error = error
    }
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

    public func shutdown() {
        calibration?.cancel()
        engine.shutdown()
    }

    // MARK: Sync

    private var calibration: CalibrationEngine?
    private var calibrationTask: Task<Void, Never>?

    public func scheduleClick(uid: String, after seconds: Double, gain: Float) -> ScheduledClick? {
        guard let r = engine.renderer(for: uid), r.isRunning else { return nil }
        let host = HostTime.offset(HostTime.now(), seconds: seconds)
        r.playTestSignal(TestSignals.click(sampleRate: r.sampleRate), timelineStart: host, gain: gain)
        let delay = engine.currentTimings()[uid]?.totalDelayMs ?? 0
        return ScheduledClick(host: host, outputDelayMs: delay)
    }

    public func setProgramMuted(_ muted: Bool) { engine.setProgramMuted(muted) }

    public func hostNow() -> UInt64 { HostTime.now() }

    public func milliseconds(from: UInt64, to: UInt64) -> Double {
        HostTime.seconds(Int64(bitPattern: to &- from)) * 1000
    }

    public func measureWithMicrophone(uids: [String], progress: @escaping (String) -> Void,
                                      completion: @escaping (MicMeasurement) -> Void) {
        calibration?.cancel()
        calibrationTask?.cancel()
        let cal = CalibrationEngine(engine: engine)
        cal.options.apply = false        // kyber. owns the delays
        cal.options.autoEQ = false
        cal.options.matchLevels = false
        cal.options.verify = false
        calibration = cal
        calibrationTask = Task { @MainActor [weak self] in
            let meter = Task { @MainActor in
                while !Task.isCancelled {
                    switch cal.phase {
                    case .listening: progress("listening to the room")
                    case .measuring(let name): progress("measuring \(name)")
                    default: break
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            var result = MicMeasurement()
            do {
                let report = try await cal.run(outputs: uids, microphoneUID: nil)
                for m in report.measurements {
                    if let l = m.latencyMs, m.confidence != .failed {
                        result.latencies[m.uid] = l
                    } else {
                        result.failures[m.uid] = m.failure ?? "not heard"
                    }
                }
            } catch is CancellationError {
                result.error = "cancelled"
            } catch {
                result.error = error.localizedDescription
            }
            meter.cancel()
            self?.calibration = nil
            completion(result)
        }
    }

    public func cancelMicrophoneMeasurement() { calibration?.cancel() }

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
