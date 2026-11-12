import AppKit
import Foundation
import Observation

/// kyber.'s state machine. Enforces exactly two distinct outputs, maps settings onto the engine,
/// and handles test sound, sleep, disconnects and blocked capture.
@MainActor
@Observable
public final class KyberController {
    public static let testDuration = 30          // FR-18
    public static let silenceSecondsForPermission = 3   // FR-24
    /// Below this the speaker's own macOS volume is flagged in its strip.
    public static let lowHardwareVolume = 0.25
    /// What "raise" sets the speaker's macOS volume to.
    public static let raisedHardwareVolume = 0.5

    public private(set) var state: RoutingState = .stopped(nil)
    public private(set) var outputs: [OutputDevice] = []
    public private(set) var settings: KyberSettings
    public private(set) var muteAll = false
    public private(set) var timingNotice: Set<Side> = []
    public private(set) var testSecondsLeft: Int?
    /// Sides whose speaker is turned down (or muted) in macOS itself, with its volume 0...1.
    public private(set) var lowHardwareVolume: [Side: Double] = [:]

    @ObservationIgnored private let engine: EngineDriving
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let log: DiagnosticsLog?
    @ObservationIgnored private let probe: ProcessProbing
    @ObservationIgnored private let volumes: DeviceVolumeControlling?
    @ObservationIgnored private var testOnlySession = false
    @ObservationIgnored private var silentSeconds = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pendingPush: DispatchWorkItem?
    @ObservationIgnored private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored private var lastUnderruns: UInt64 = 0

    public init(engine: EngineDriving, store: SettingsStore, log: DiagnosticsLog?,
                probe: ProcessProbing, volumes: DeviceVolumeControlling? = nil, runsTimers: Bool = true) {
        self.engine = engine
        self.store = store
        self.log = log
        self.probe = probe
        self.volumes = volumes
        self.settings = store.load()
        self.outputs = engine.outputDevices
        engine.onChange = { [weak self] in self?.engineChanged() }
        engine.onReconnected = { [weak self] uid in self?.outputReconnected(uid) }
        engine.onEvent = { [weak self] message in self?.log?.log("engine: \(message)") }
        refreshNames()
        pushConfig()
        refreshHardwareVolumes()
        log?.log("launched, stopped (FR-27); \(outputs.count) outputs")
        if runsTimers {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSleep() }
            }
        }
    }

    // MARK: - Derived

    public func device(for side: Side) -> OutputDevice? {
        settings.uid(for: side).flatMap { uid in outputs.first { $0.uid == uid } }
    }

    public func memory(for side: Side) -> DeviceMemory? { settings.memory(for: side) }

    public func isAlive(_ side: Side) -> Bool { device(for: side)?.isAlive == true }

    /// Why play is disabled, or nil when both speakers are ready (FR-5).
    public var notReadyReason: String? {
        guard let a = settings.outputA else { return "choose speaker a" }
        guard let b = settings.outputB else { return "choose speaker b" }
        if a == b { return KyberError.sameDevice.message }
        for side in Side.allCases where !isAlive(side) {
            let name = device(for: side)?.name ?? settings.memory(for: side)?.lastKnownName ?? "speaker \(side.letter)"
            return "\(name) is off"
        }
        return nil
    }

    public var canStart: Bool { notReadyReason == nil }
    public var isRouting: Bool { engine.isRunning }
    public var hasAnySpeakerChosen: Bool { settings.outputA != nil || settings.outputB != nil }

    // MARK: - Outputs

    public func assign(_ uid: String?, to side: Side) throws {
        if let uid, uid == settings.uid(for: side.other) { throw KyberError.sameDevice }
        guard uid != settings.uid(for: side) else { return }
        settings.setUID(uid, for: side)
        if let uid, settings.devices[uid] == nil {
            let name = outputs.first { $0.uid == uid }?.name ?? uid
            settings.devices[uid] = DeviceMemory(lastKnownName: name)
        }
        timingNotice.remove(side)
        log?.log("speaker \(side.letter) -> \(uid.flatMap { u in outputs.first { $0.uid == u }?.name } ?? "none")")
        persist()
        pushConfig()
        refreshHardwareVolumes()
        updateRoutingState()
    }

    // MARK: - Routing

    public func start() throws {
        guard testSecondsLeft == nil, !engine.isRunning else { return }
        if let reason = notReadyReason {
            throw settings.outputA != nil && settings.outputA == settings.outputB
                ? KyberError.sameDevice : KyberError.notReady(reason)
        }
        guard probe.ownProcessObjectExists() else {
            fail(.exclusionFailed)
            throw KyberError.exclusionFailed
        }
        timingNotice = []
        silentSeconds = 0
        raiseLowHardwareVolumes()
        pushConfig(immediately: true)
        engine.setMasterMuted(muteAll)
        engine.setRunning(true)

        if let failure = engine.captureFailure {
            engine.setRunning(false)
            let error: KyberError = failure.contains("Exclude kyber.") ? .exclusionFailed : .captureFailed(failure)
            fail(error)
            throw error
        }
        let active = engine.activeOutputUIDs
        let missing = Side.allCases.filter { side in !active.contains(settings.uid(for: side) ?? "") }
        if !missing.isEmpty {
            engine.setRunning(false)
            let names = missing.map { device(for: $0)?.name ?? "speaker \($0.letter)" }.joined(separator: " and ")
            fail(.outputFailed(names))
            throw KyberError.outputFailed(names)
        }
        state = .playing
        lastUnderruns = engine.underrunCount
        log?.log("playing: a=\(device(for: .a)?.name ?? "?") \(device(for: .a)?.sampleRateLabel ?? "") b=\(device(for: .b)?.name ?? "?") \(device(for: .b)?.sampleRateLabel ?? "") \(settings.channelMode.rawValue)")
    }

    public func stop(reason: StopReason = .user) {
        if testSecondsLeft != nil {
            engine.stopClicks()
            testSecondsLeft = nil
        }
        testOnlySession = false
        silentSeconds = 0
        engine.setRunning(false)
        state = .stopped(reason == .user ? nil : reason)
        log?.log("stopped (\(reason))")
    }

    public func toggleRun() {
        if engine.isRunning { stop() } else { try? start() }
    }

    public func dismissError() {
        if case .error = state { state = .stopped(nil) }
    }

    // MARK: - Test sound (FR-16 to FR-18)

    public func startTest() {
        guard testSecondsLeft == nil else { return }
        if !engine.isRunning {
            do { try start() } catch { return }
            testOnlySession = true
        }
        testSecondsLeft = KyberController.testDuration
        timingNotice = []
        engine.startClicks(uids: clickTargets())
        log?.log("test started")
        updateRoutingState()
    }

    public func stopTest() {
        guard testSecondsLeft != nil else { return }
        engine.stopClicks()
        testSecondsLeft = nil
        log?.log("test stopped")
        if testOnlySession {
            testOnlySession = false
            stop()
        } else {
            updateRoutingState()
        }
    }

    public func toggleTest() {
        if testSecondsLeft == nil { startTest() } else { stopTest() }
    }

    private func clickTargets() -> Set<String> {
        Set(Side.allCases.compactMap { isAlive($0) ? settings.uid(for: $0) : nil })
    }

    // MARK: - Per-speaker controls

    public func setVolume(_ volume: Double, side: Side) {
        mutateMemory(side) { $0.volume = min(max(volume, 0), 1) }
        pushConfig()
        refreshClicksIfTesting()
    }

    public func setDelay(_ ms: Int, side: Side) {
        mutateMemory(side) { $0.delayMs = min(max(ms, 0), DeviceMemory.maxDelayMs) }
        timingNotice.remove(side)
        pushConfig()   // rate-limited to one engine update per 50 ms (FR-14)
    }

    public func nudgeDelay(_ by: Int, side: Side) {
        setDelay((memory(for: side)?.delayMs ?? 0) + by, side: side)
    }

    public func setMuted(_ muted: Bool, side: Side) {
        mutateMemory(side) { $0.muted = muted }
        pushConfig(immediately: true)
        refreshClicksIfTesting()
    }

    public func toggleMute(_ side: Side) {
        setMuted(!(memory(for: side)?.muted ?? false), side: side)
    }

    public func setMuteAll(_ muted: Bool) {
        muteAll = muted
        engine.setMasterMuted(muted)
        refreshClicksIfTesting()
    }

    public func setChannelMode(_ mode: ChannelChoice) {
        guard mode != settings.channelMode else { return }
        settings.channelMode = mode
        persist()
        pushConfig(immediately: true)
    }

    public func dismissTimingNotice(_ side: Side) { timingNotice.remove(side) }

    /// Turns the speaker up in macOS (and unmutes it) so kyber.'s slider has room to work.
    public func raiseHardwareVolume(_ side: Side) {
        guard let volumes, let uid = settings.uid(for: side), isAlive(side) else { return }
        volumes.setHardwareVolume(uid: uid, to: KyberController.raisedHardwareVolume)
        log?.log("\(device(for: side)?.name ?? uid) macOS volume raised to \(Int(KyberController.raisedHardwareVolume * 100))%")
        refreshHardwareVolumes()
    }

    /// On play, turns up any chosen speaker left low or muted in macOS, so kyber.'s slider is what
    /// sets the level. Later changes the user makes are left alone and only flagged in the strip.
    private func raiseLowHardwareVolumes() {
        refreshHardwareVolumes()
        for side in Side.allCases where lowHardwareVolume[side] != nil { raiseHardwareVolume(side) }
    }

    /// Re-reads each chosen speaker's macOS volume. Runs every second, since the user can change it elsewhere.
    public func refreshHardwareVolumes() {
        guard let volumes else { return }
        var low: [Side: Double] = [:]
        for side in Side.allCases {
            guard let uid = settings.uid(for: side), isAlive(side),
                  let v = volumes.hardwareVolume(uid: uid), v < KyberController.lowHardwareVolume else { continue }
            low[side] = v
        }
        if low != lowHardwareVolume { lowHardwareVolume = low }
    }

    // MARK: - Lifecycle

    /// Called once a second.
    public func tick() {
        refreshHardwareVolumes()
        if let left = testSecondsLeft {
            if left <= 1 { stopTest() } else { testSecondsLeft = left - 1; updateRoutingState() }
        }
        guard engine.isRunning else { return }
        if testSecondsLeft == nil {
            if engine.captureLevelDb <= -119, probe.otherProcessIsPlaying() {
                silentSeconds += 1
            } else {
                silentSeconds = 0
            }
            if silentSeconds >= KyberController.silenceSecondsForPermission {
                log?.log("capture silent while other apps play: permission likely blocked", level: .warning)
                stop(reason: .captureFailed)
                fail(.permissionBlocked)
                return
            }
        }
        let underruns = engine.underrunCount
        if underruns > lastUnderruns {
            log?.log("underruns +\(underruns - lastUnderruns)", level: .warning)
        }
        lastUnderruns = underruns
    }

    public func handleSleep() {
        guard engine.isRunning || testSecondsLeft != nil else { return }
        stop(reason: .sleep)   // FR-23: after wake, selections stay and play must be pressed
    }

    public func shutdown() {
        store.saveNow()
        engine.shutdown()
        log?.log("quit")
    }

    public func diagnosticsText() -> String {
        var lines = ["kyber. diagnostics", "state: \(state)"]
        for d in outputs {
            lines.append("output: \(d.name) [\(d.uid)] \(d.isAlive ? "on" : "off") \(d.sampleRateLabel)")
        }
        for side in Side.allCases {
            let m = memory(for: side)
            lines.append("speaker \(side.letter): \(device(for: side)?.name ?? "none") vol \(Int((m?.volume ?? 0) * 100))% delay \(m?.delayMs ?? 0) ms\(m?.muted == true ? " muted" : "")")
        }
        lines.append("--- recent log ---")
        lines.append(contentsOf: log?.recentLines() ?? [])
        return lines.joined(separator: "\n")
    }

    // MARK: - Internals

    private func fail(_ error: KyberError) {
        state = .error(error)
        log?.log("error: \(error)", level: .error)
    }

    private func mutateMemory(_ side: Side, _ change: (inout DeviceMemory) -> Void) {
        guard let uid = settings.uid(for: side) else { return }
        var m = settings.devices[uid] ?? DeviceMemory(lastKnownName: device(for: side)?.name ?? uid)
        change(&m)
        settings.devices[uid] = m
        persist()
    }

    private func persist() { store.save(settings) }

    private func refreshClicksIfTesting() {
        if testSecondsLeft != nil { engine.startClicks(uids: clickTargets()) }
    }

    private func pushConfig(immediately: Bool = false) {
        if immediately {
            pendingPush?.cancel()
            pendingPush = nil
            applyToEngine()
            return
        }
        guard pendingPush == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingPush = nil
                self?.applyToEngine()
            }
        }
        pendingPush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    /// Applies pending settings now (used by tests to skip the 50 ms coalescing).
    public func flushPendingConfig() { pushConfig(immediately: true) }

    private func applyToEngine() {
        var configs: [String: OutputConfig] = [:]
        for side in Side.allCases {
            guard let uid = settings.uid(for: side) else { continue }
            let m = settings.devices[uid] ?? DeviceMemory(lastKnownName: uid)
            configs[uid] = OutputConfig(volume: m.volume, muted: m.muted, delayMs: m.delayMs)
        }
        engine.apply(outputs: configs, mono: settings.channelMode == .mono)
    }

    private func refreshNames() {
        var changed = false
        for d in outputs where settings.devices[d.uid] != nil && settings.devices[d.uid]?.lastKnownName != d.name {
            settings.devices[d.uid]?.lastKnownName = d.name
            changed = true
        }
        if changed { persist() }
    }

    private func engineChanged() {
        let before = Dictionary(uniqueKeysWithValues: outputs.map { ($0.uid, $0.isAlive) })
        outputs = engine.outputDevices
        for side in Side.allCases {
            guard let d = device(for: side) else { continue }
            let was = before[d.uid] ?? false
            if was != d.isAlive { log?.log("\(d.name) \(d.isAlive ? "connected" : "disconnected")", level: d.isAlive ? .info : .warning) }
        }
        refreshNames()
        pushConfig(immediately: true)   // newly registered devices get their profile
        refreshHardwareVolumes()
        updateRoutingState()
    }

    private func outputReconnected(_ uid: String) {
        guard engine.isRunning, let side = Side.allCases.first(where: { settings.uid(for: $0) == uid }) else { return }
        timingNotice.insert(side)   // FR-21
        log?.log("\(device(for: side)?.name ?? uid) back, faded in; check timing")
        updateRoutingState()
    }

    private func updateRoutingState() {
        guard engine.isRunning else {
            switch state {
            case .stopped, .error: break
            default: state = .stopped(nil)
            }
            return
        }
        if let failure = engine.captureFailure {
            stop(reason: .captureFailed)
            fail(.captureFailed(failure))
            return
        }
        let aliveA = isAlive(.a), aliveB = isAlive(.b)
        if !aliveA && !aliveB {
            stop(reason: .bothLost)   // FR-22
            return
        }
        if !aliveA || !aliveB {
            if testSecondsLeft != nil { stopTest() }   // FR-18: interruptions end the test
            guard engine.isRunning else { return }
            state = .degraded(lost: aliveA ? .b : .a)   // FR-20
            return
        }
        if let left = testSecondsLeft {
            state = .test(secondsLeft: left)
        } else {
            state = .playing
        }
    }
}
