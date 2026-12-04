import AppKit
import Foundation
import Observation
import SyncForgeCore

/// kyber.'s state machine. Enforces two to four distinct outputs, maps settings onto the engine,
/// and handles test sound, sync, sleep, disconnects and blocked capture.
@MainActor
@Observable
public final class KyberController {
    public static let testDuration = 30          // FR-18
    public static let silenceSecondsForPermission = 3   // FR-24
    /// Below this the speaker's own macOS volume is flagged in its strip.
    public static let lowHardwareVolume = 0.25
    /// What "raise" sets the speaker's macOS volume to.
    public static let raisedHardwareVolume = 0.5
    /// Sync clicks play at this level times the device's kyber. volume (at least 30 %).
    public static let syncClickDb = -12.0

    public private(set) var state: RoutingState = .stopped(nil)
    public private(set) var outputs: [OutputDevice] = []
    public private(set) var settings: KyberSettings
    public private(set) var muteAll = false
    public private(set) var timingNotice: Set<Side> = []
    public private(set) var testSecondsLeft: Int?
    /// Sides whose speaker is turned down (or muted) in macOS itself, with its volume 0...1.
    public private(set) var lowHardwareVolume: [Side: Double] = [:]
    /// Progress of a running sync, nil otherwise.
    public private(set) var sync: SyncStatus?
    /// The last sync that set the delays; cleared when a delay is edited by hand.
    public private(set) var lastSync: SyncResult?
    /// Why the last sync didn't apply, shown until dismissed or another sync starts.
    public private(set) var syncFailure: String?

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

    // Sync internals. `schedule` and `randomGap` are injectable so tests can step through a sync.
    @ObservationIgnored public var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    @ObservationIgnored public var randomGap: () -> Double = { Double.random(in: TapSync.gapSeconds) }
    @ObservationIgnored private var tapSync: TapSync?
    @ObservationIgnored private var pendingClick: ScheduledClick?
    @ObservationIgnored private var syncGeneration = 0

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
        log?.log("launched, stopped (FR-27); \(outputs.count) outputs, \(settings.slots.count) slots")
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

    /// The slots in use, a first.
    public var sides: [Side] { settings.sides }

    public func device(for side: Side) -> OutputDevice? {
        settings.uid(for: side).flatMap { uid in outputs.first { $0.uid == uid } }
    }

    public func memory(for side: Side) -> DeviceMemory? { settings.memory(for: side) }

    public func isAlive(_ side: Side) -> Bool { device(for: side)?.isAlive == true }

    public func name(for side: Side) -> String {
        memory(for: side)?.nickname ?? device(for: side)?.name ?? memory(for: side)?.lastKnownName ?? "speaker \(side.letter)"
    }

    /// Why play is disabled, or nil when every slot is ready (FR-5).
    public var notReadyReason: String? {
        for side in sides where settings.uid(for: side) == nil { return "choose speaker \(side.letter)" }
        for side in sides where !isAlive(side) { return "\(name(for: side)) is off" }
        return nil
    }

    public var canStart: Bool { notReadyReason == nil }
    public var isRouting: Bool { engine.isRunning }
    public var hasAnySpeakerChosen: Bool { settings.slots.contains { $0 != nil } }
    public var isSyncing: Bool { sync != nil }
    public var canSync: Bool { sync == nil && (canStart || (isRouting && sides.allSatisfy(isAlive))) }

    // MARK: - Outputs

    public func assign(_ uid: String?, to side: Side) throws {
        guard side.index < settings.slots.count, sync == nil else { return }
        if let uid, let other = settings.side(of: uid), other != side { throw KyberError.sameDevice }
        guard uid != settings.uid(for: side) else { return }
        settings.setUID(uid, for: side)
        if let uid, settings.devices[uid] == nil {
            let name = outputs.first { $0.uid == uid }?.name ?? uid
            settings.devices[uid] = DeviceMemory(lastKnownName: name)
        }
        timingNotice.remove(side)
        lastSync = nil
        log?.log("speaker \(side.letter) -> \(uid.flatMap { u in outputs.first { $0.uid == u }?.name } ?? "none")")
        applySavedLags()
        persist()
        pushConfig()
        refreshHardwareVolumes()
        updateRoutingState()
    }

    /// Adds an empty slot (c, then d).
    public func addSpeaker() {
        guard settings.canAddSlot, sync == nil else { return }
        settings.slots.append(nil)
        log?.log("added slot \(sides.last!.letter)")
        persist()
    }

    /// Removes a slot; later slots move up a letter. At least two stay.
    public func removeSpeaker(_ side: Side) {
        guard settings.canRemoveSlot, sync == nil, side.index < settings.slots.count else { return }
        log?.log("removed slot \(side.letter) (\(settings.uid(for: side).map { _ in name(for: side) } ?? "empty"))")
        settings.slots.remove(at: side.index)
        // Per-side UI state follows the devices to their new letters.
        timingNotice = Set(timingNotice.compactMap { shifted($0, removing: side) })
        lastSync = nil
        applySavedLags()
        persist()
        pushConfig(immediately: true)
        refreshHardwareVolumes()
        updateRoutingState()
    }

    private func shifted(_ s: Side, removing removed: Side) -> Side? {
        if s == removed { return nil }
        return s > removed ? Side.allCases[s.index - 1] : s
    }

    // MARK: - Routing

    public func start() throws {
        guard testSecondsLeft == nil, sync == nil, !engine.isRunning else { return }
        if let reason = notReadyReason { throw KyberError.notReady(reason) }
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
        let missing = sides.filter { !active.contains(settings.uid(for: $0) ?? "") }
        if !missing.isEmpty {
            engine.setRunning(false)
            let names = missing.map { name(for: $0) }.joined(separator: " and ")
            fail(.outputFailed(names))
            throw KyberError.outputFailed(names)
        }
        state = .playing
        lastUnderruns = engine.underrunCount
        let summary = sides.map { "\($0.letter)=\(name(for: $0)) \(device(for: $0)?.sampleRateLabel ?? "")" }
        log?.log("playing: \(summary.joined(separator: " ")) \(settings.channelMode.rawValue)")
    }

    public func stop(reason: StopReason = .user) {
        if sync != nil { endSync(apply: nil, failure: nil, endSession: false) }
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

    /// Starts routing for a test or sync if it isn't on yet; that session ends with the test or sync.
    private func ensureSession() -> Bool {
        guard !engine.isRunning else { return true }
        do { try start() } catch { return false }
        testOnlySession = true
        return true
    }

    private func endTemporarySession() {
        if testOnlySession {
            testOnlySession = false
            stop()
        } else {
            updateRoutingState()
        }
    }

    // MARK: - Test sound (FR-16 to FR-18)

    public func startTest() {
        guard testSecondsLeft == nil, sync == nil, ensureSession() else { return }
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
        endTemporarySession()
    }

    public func toggleTest() {
        if testSecondsLeft == nil { startTest() } else { stopTest() }
    }

    private func clickTargets() -> Set<String> {
        Set(sides.compactMap { isAlive($0) ? settings.uid(for: $0) : nil })
    }

    // MARK: - Sync

    /// Tap sync: each device in turn plays clicks at random moments and the listener taps on each.
    public func startTapSync() {
        guard beginSync(.tap) else { return }
        tapSync = TapSync(order: sides)
        log?.log("tap sync started: \(sides.map(\.letter).joined())")
        scheduleNextClick()
    }

    /// The listener heard a click. Taps outside the accepted window are ignored.
    public func tap() {
        guard var t = tapSync, let click = pendingClick else { return }
        let lag = engine.milliseconds(from: click.host, to: engine.hostNow()) - click.outputDelayMs
        guard t.record(lagMs: lag) else { return }
        pendingClick = nil
        t.clickDone()
        tapSync = t
        syncGeneration += 1
        let generation = syncGeneration
        updateTapStatus()
        schedule(0.25) { [weak self] in
            guard let self, generation == self.syncGeneration else { return }
            self.scheduleNextClick()
        }
    }

    /// Mic sync: the Mac's microphone measures a chirp from each speaker.
    public func startMicSync() {
        guard beginSync(.mic) else { return }
        let uids = sides.compactMap { settings.uid(for: $0) }
        sync = SyncStatus(method: .mic, message: "starting", side: nil, step: 0, total: uids.count)
        log?.log("mic sync started")
        syncGeneration += 1
        let generation = syncGeneration
        engine.measureWithMicrophone(uids: uids, progress: { [weak self] message in
            guard let self, generation == self.syncGeneration, self.sync != nil else { return }
            self.sync?.message = message
        }, completion: { [weak self] result in
            guard let self, generation == self.syncGeneration, self.sync != nil else { return }
            self.finishMicSync(result)
        })
    }

    public func cancelSync() {
        guard sync != nil else { return }
        log?.log("sync cancelled")
        endSync(apply: nil, failure: nil)
    }

    public func dismissSyncFailure() { syncFailure = nil }

    private func beginSync(_ method: SyncMethod) -> Bool {
        guard sync == nil, sides.allSatisfy(isAlive) else { return false }
        if testSecondsLeft != nil {
            engine.stopClicks()
            testSecondsLeft = nil
        }
        guard ensureSession() else { return false }
        syncFailure = nil
        timingNotice = []
        sync = SyncStatus(method: method, message: "", side: nil, step: 0, total: 0)
        engine.setProgramMuted(true)
        updateRoutingState()
        return true
    }

    private func scheduleNextClick() {
        guard sync != nil, let t = tapSync else { return }
        guard let side = t.current, let uid = settings.uid(for: side) else {
            finishTapSync()
            return
        }
        let gap = randomGap()
        guard let click = engine.scheduleClick(uid: uid, after: gap, gain: syncClickGain(side)) else {
            log?.log("tap sync: \(name(for: side)) didn't play", level: .warning)
            endSync(apply: nil, failure: "\(name(for: side)) didn't play")
            return
        }
        pendingClick = click
        updateTapStatus()
        syncGeneration += 1
        let generation = syncGeneration
        // Give up on this click once it's long past: the gap, the output's delay and the tap window.
        schedule(gap + click.outputDelayMs / 1000 + TapSync.acceptMs.upperBound / 1000) { [weak self] in
            guard let self, generation == self.syncGeneration, var t = self.tapSync else { return }
            self.pendingClick = nil
            t.clickDone()
            self.tapSync = t
            self.scheduleNextClick()
        }
    }

    private func updateTapStatus() {
        guard let t = tapSync else { return }
        let side = t.current
        sync = SyncStatus(method: .tap, message: side.map { "tap when you hear \(name(for: $0))" } ?? "",
                          side: side, step: t.clicksPlayed, total: TapSync.clicksPerDevice)
    }

    private func finishTapSync() {
        guard let t = tapSync else { return }
        let (latencies, failures) = t.latencies()
        for side in sides {
            let taps = t.lags[side]?.map { String(Int($0.rounded())) }.joined(separator: " ") ?? ""
            let outcome = latencies[side].map { "\(Int($0.rounded())) ms" } ?? failures[side] ?? "?"
            log?.log("tap sync \(side.letter): taps \(taps) ms -> \(outcome)")
        }
        if let side = sides.first(where: { failures[$0] != nil }) {
            endSync(apply: nil, failure: "\(side.letter): \(failures[side]!) · try again")
        } else {
            endSync(apply: SyncResult(method: .tap, latencies: latencies, delays: KyberSync.delays(latencies: latencies)),
                    failure: nil)
        }
    }

    private func finishMicSync(_ result: MicMeasurement) {
        if let error = result.error {
            endSync(apply: nil, failure: error == "cancelled" ? nil : "mic: \(error.lowercased())")
            return
        }
        var latencies: [Side: Double] = [:]
        for side in sides {
            guard let uid = settings.uid(for: side) else { continue }
            if let l = result.latencies[uid] {
                latencies[side] = l
                log?.log("mic sync \(side.letter): \(Int(l.rounded())) ms")
            } else {
                log?.log("mic sync \(side.letter): \(result.failures[uid] ?? "not measured")", level: .warning)
            }
        }
        if let side = sides.first(where: { latencies[$0] == nil }) {
            endSync(apply: nil, failure: "mic couldn't hear \(side.letter) · try tap")
        } else {
            endSync(apply: SyncResult(method: .mic, latencies: latencies, delays: KyberSync.delays(latencies: latencies)),
                    failure: nil)
        }
    }

    /// Ends a sync, applying its delays when it succeeded.
    private func endSync(apply result: SyncResult?, failure: String?, endSession: Bool = true) {
        let wasMic = sync?.method == .mic
        syncGeneration += 1
        tapSync = nil
        pendingClick = nil
        sync = nil
        if wasMic { engine.cancelMicrophoneMeasurement() }
        engine.stopClicks()
        engine.setProgramMuted(false)
        if let result {
            for (side, ms) in result.delays {
                mutateMemory(side) {
                    $0.delayMs = ms
                    if let lag = result.latencies[side] { $0.lags[result.method.rawValue] = lag }
                }
            }
            pushConfig(immediately: true)
            lastSync = result
            let summary = sides.map { "\($0.letter) \(result.delays[$0] ?? 0)" }.joined(separator: ", ")
            log?.log("synced by \(result.method.rawValue): delays \(summary) ms")
        }
        if let failure {
            syncFailure = failure
            log?.log("sync failed: \(failure)", level: .warning)
        }
        if endSession { endTemporarySession() }
    }

    /// When every slot holds a device with a saved lag from the same method, sets the delays from
    /// those lags, so a new mix of devices lines up without a fresh sync. Otherwise leaves delays alone.
    private func applySavedLags() {
        guard sync == nil, sides.allSatisfy({ settings.uid(for: $0) != nil }) else { return }
        let memories = sides.compactMap { memory(for: $0) }
        guard memories.count == sides.count, let method = KyberSync.savedMethod(for: memories) else { return }
        var latencies: [Side: Double] = [:]
        for side in sides { latencies[side] = memory(for: side)?.lag(method) }
        let delays = KyberSync.delays(latencies: latencies)
        for (side, ms) in delays { mutateMemory(side) { $0.delayMs = ms } }
        lastSync = SyncResult(method: method, latencies: latencies, delays: delays, fromSavedLags: true)
        let summary = sides.map { "\($0.letter) \(delays[$0] ?? 0)" }.joined(separator: ", ")
        log?.log("delays from saved \(method.rawValue) lags: \(summary) ms")
    }

    /// Drops a device's saved lags (both methods).
    public func forgetSavedLag(_ side: Side) {
        guard memory(for: side)?.lags.isEmpty == false else { return }
        mutateMemory(side) { $0.lags = [:] }
        if lastSync?.fromSavedLags == true { lastSync = nil }
        log?.log("forgot saved lag for \(name(for: side))")
    }

    private func syncClickGain(_ side: Side) -> Float {
        let volume = max(memory(for: side)?.volume ?? DeviceMemory.defaultVolume, 0.3)
        return TestSignals.dbToGain(KyberController.syncClickDb) * Float(SyncMath.sliderGain(volume))
    }

    // MARK: - Per-speaker controls

    public func setVolume(_ volume: Double, side: Side) {
        mutateMemory(side) { $0.volume = min(max(volume, 0), 1) }
        pushConfig()
        refreshClicksIfTesting()
    }

    public func setDelay(_ ms: Int, side: Side) {
        guard sync == nil else { return }
        let clamped = min(max(ms, 0), DeviceMemory.maxDelayMs)
        if memory(for: side)?.delayMs != clamped { lastSync = nil }   // edited by hand: no longer the synced value
        mutateMemory(side) { $0.delayMs = clamped }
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
        log?.log("\(name(for: side)) macOS volume raised to \(Int(KyberController.raisedHardwareVolume * 100))%")
        refreshHardwareVolumes()
    }

    /// On play, turns up any chosen speaker left low or muted in macOS, so kyber.'s slider is what
    /// sets the level. Later changes the user makes are left alone and only flagged in the strip.
    private func raiseLowHardwareVolumes() {
        refreshHardwareVolumes()
        for side in sides where lowHardwareVolume[side] != nil { raiseHardwareVolume(side) }
    }

    /// Re-reads each chosen speaker's macOS volume. Runs every second, since the user can change it elsewhere.
    public func refreshHardwareVolumes() {
        guard let volumes else { return }
        var low: [Side: Double] = [:]
        for side in sides {
            guard let uid = settings.uid(for: side), isAlive(side),
                  let v = volumes.hardwareVolume(uid: uid), v < KyberController.lowHardwareVolume else { continue }
            low[side] = v
        }
        if low != lowHardwareVolume { lowHardwareVolume = low }
    }

    // MARK: - Setups (FR-37)

    /// The saved setup with exactly the current devices, in the same slots, if any.
    public var currentSetup: Setup? {
        let slots = settings.slots
        guard slots.allSatisfy({ $0 != nil }) else { return nil }
        return settings.setups.first { $0.slots == slots.compactMap { $0 } }
    }

    /// Whether the current levels, delays or mode differ from `setup`'s saved ones.
    public func differs(from setup: Setup) -> Bool {
        guard setup.slots == settings.slots.compactMap({ $0 }) else { return true }
        if setup.channelMode != settings.channelMode { return true }
        return setup.slots.contains { uid in
            guard let saved = setup.devices[uid], let m = settings.devices[uid] else { return true }
            return abs(saved.volume - m.volume) > 0.0001 || saved.muted != m.muted || saved.delayMs != m.delayMs
        }
    }

    /// Saves the current devices, levels, delays and mode under `name`. A setup with the same name
    /// (any case) is replaced.
    @discardableResult
    public func saveSetup(named name: String) throws -> Setup {
        guard let clean = DeviceMemory.cleanName(name) else { throw SetupError.noName }
        guard settings.slots.allSatisfy({ $0 != nil }) else { throw SetupError.incomplete }
        let existing = settings.setups.firstIndex { $0.name.lowercased() == clean.lowercased() }
        let setup = snapshot(id: existing.map { settings.setups[$0].id } ?? UUID(), name: clean)
        if let existing { settings.setups[existing] = setup } else { settings.setups.append(setup) }
        log?.log("saved setup \(clean): \(setup.slots.count) devices")
        persist()
        return setup
    }

    /// Replaces a setup's devices and values with the current ones, keeping its name.
    public func updateSetup(_ id: UUID) throws {
        guard let i = settings.setups.firstIndex(where: { $0.id == id }) else { return }
        guard settings.slots.allSatisfy({ $0 != nil }) else { throw SetupError.incomplete }
        settings.setups[i] = snapshot(id: id, name: settings.setups[i].name)
        log?.log("updated setup \(settings.setups[i].name)")
        persist()
    }

    /// Puts a setup's devices in the slots and restores their levels, delays and mode. Works while
    /// playing; a device that isn't connected shows as off. Not during a sync.
    public func applySetup(_ id: UUID) {
        guard sync == nil, let setup = settings.setups.first(where: { $0.id == id }) else { return }
        if testSecondsLeft != nil { stopTest() }
        settings.slots = setup.slots.map { Optional($0) }
        settings.channelMode = setup.channelMode
        for uid in setup.slots {
            let saved = setup.devices[uid] ?? SetupDevice(name: uid)
            var m = settings.devices[uid] ?? DeviceMemory(lastKnownName: outputs.first { $0.uid == uid }?.name ?? saved.name)
            m.volume = saved.volume
            m.muted = saved.muted
            m.delayMs = saved.delayMs
            settings.devices[uid] = m
        }
        timingNotice = []
        lastSync = nil
        log?.log("applied setup \(setup.name)")
        persist()
        pushConfig(immediately: true)
        refreshHardwareVolumes()
        updateRoutingState()
    }

    public func renameSetup(_ id: UUID, to name: String) throws {
        guard let i = settings.setups.firstIndex(where: { $0.id == id }) else { return }
        guard let clean = DeviceMemory.cleanName(name) else { throw SetupError.noName }
        if settings.setups.contains(where: { $0.id != id && $0.name.lowercased() == clean.lowercased() }) {
            throw SetupError.nameTaken
        }
        settings.setups[i].name = clean
        persist()
    }

    public func deleteSetup(_ id: UUID) {
        guard let i = settings.setups.firstIndex(where: { $0.id == id }) else { return }
        log?.log("deleted setup \(settings.setups[i].name)")
        settings.setups.remove(at: i)
        persist()
    }

    /// Moves a setup up or down the list.
    public func moveSetup(_ id: UUID, by offset: Int) {
        guard let i = settings.setups.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(i + offset, 0), settings.setups.count - 1)
        guard i != j else { return }
        settings.setups.swapAt(i, j)
        persist()
    }

    /// What a setup's device is called now: its nickname or system name, else the name it was saved with.
    public func deviceName(_ uid: String, in setup: Setup? = nil) -> String {
        settings.devices[uid]?.nickname ?? outputs.first { $0.uid == uid }?.name
            ?? settings.devices[uid]?.lastKnownName ?? setup?.devices[uid]?.name ?? uid
    }

    private func snapshot(id: UUID, name: String) -> Setup {
        let slots = settings.slots.compactMap { $0 }
        var devices: [String: SetupDevice] = [:]
        for uid in slots {
            let m = settings.devices[uid] ?? DeviceMemory(lastKnownName: uid)
            devices[uid] = SetupDevice(name: outputs.first { $0.uid == uid }?.name ?? m.lastKnownName,
                                       volume: m.volume, muted: m.muted, delayMs: m.delayMs)
        }
        return Setup(id: id, name: name, slots: slots, channelMode: settings.channelMode, devices: devices)
    }

    // MARK: - Device profiles (FR-38)

    /// Every device kyber. remembers: in a slot first, then connected, then by name.
    public var deviceProfiles: [DeviceProfile] {
        settings.devices.map { uid, memory in
            let output = outputs.first { $0.uid == uid }
            return DeviceProfile(uid: uid, memory: memory, systemName: output?.name ?? memory.lastKnownName,
                                 isConnected: output?.isAlive == true, side: settings.side(of: uid),
                                 setups: settings.setups.filter { $0.slots.contains(uid) }.map(\.name))
        }
        .sorted { a, b in
            if (a.side != nil) != (b.side != nil) { return a.side != nil }
            if let x = a.side, let y = b.side { return x < y }
            if a.isConnected != b.isConnected { return a.isConnected }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Gives a device a name of its own; empty clears it.
    public func renameDevice(_ uid: String, to nickname: String) {
        guard settings.devices[uid] != nil else { return }
        let clean = DeviceMemory.cleanName(nickname)
        guard settings.devices[uid]?.nickname != clean else { return }
        settings.devices[uid]?.nickname = clean
        log?.log("device \(settings.devices[uid]?.lastKnownName ?? uid) named \(clean ?? "(system name)")")
        persist()
    }

    /// Drops a device's saved lags, by UID.
    public func forgetLags(_ uid: String) {
        guard settings.devices[uid]?.lags.isEmpty == false else { return }
        settings.devices[uid]?.lags = [:]
        if lastSync?.fromSavedLags == true, settings.side(of: uid) != nil { lastSync = nil }
        log?.log("forgot saved lag for \(settings.devices[uid]?.displayName ?? uid)")
        persist()
    }

    /// Forgets everything kyber. remembers about a device. Not while it's in a slot. Setups that use
    /// it keep their own copy and bring it back when applied.
    public func forgetDevice(_ uid: String) throws {
        if let side = settings.side(of: uid) { throw SetupError.deviceInUse(side) }
        guard let m = settings.devices.removeValue(forKey: uid) else { return }
        log?.log("forgot device \(m.displayName)")
        persist()
    }

    // MARK: - Lifecycle

    /// Called once a second.
    public func tick() {
        refreshHardwareVolumes()
        if let left = testSecondsLeft {
            if left <= 1 { stopTest() } else { testSecondsLeft = left - 1; updateRoutingState() }
        }
        guard engine.isRunning else { return }
        if testSecondsLeft == nil, sync == nil {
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
        guard engine.isRunning || testSecondsLeft != nil || sync != nil else { return }
        stop(reason: .sleep)   // FR-23: after wake, selections stay and play must be pressed
    }

    public func shutdown() {
        if sync != nil { endSync(apply: nil, failure: nil, endSession: false) }
        store.saveNow()
        engine.shutdown()
        log?.log("quit")
    }

    public func diagnosticsText() -> String {
        var lines = ["kyber. diagnostics", "state: \(state)"]
        for d in outputs {
            lines.append("output: \(d.name) [\(d.uid)] \(d.isAlive ? "on" : "off") \(d.sampleRateLabel)")
        }
        for side in sides {
            let m = memory(for: side)
            lines.append("speaker \(side.letter): \(device(for: side)?.name ?? "none") vol \(Int((m?.volume ?? 0) * 100))% delay \(m?.delayMs ?? 0) ms\(m?.muted == true ? " muted" : "")")
        }
        if let s = lastSync {
            let values = sides.map { "\($0.letter) \(Int((s.latencies[$0] ?? 0).rounded()))" }.joined(separator: ", ")
            lines.append("last sync: \(s.method.rawValue), latencies \(values) ms")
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
        for side in sides {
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
        for side in sides {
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
        guard engine.isRunning, let side = settings.side(of: uid) else { return }
        timingNotice.insert(side)   // FR-21
        log?.log("\(name(for: side)) back, faded in; check timing")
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
        let chosen = sides.filter { settings.uid(for: $0) != nil }
        let lost = chosen.filter { !isAlive($0) }
        if !chosen.isEmpty, lost.count == chosen.count {
            stop(reason: .allLost)   // FR-22
            return
        }
        if !lost.isEmpty {
            if testSecondsLeft != nil { stopTest() }   // FR-18: interruptions end the test
            if sync != nil {
                endSync(apply: nil, failure: "\(name(for: lost[0])) dropped during sync")
            }
            guard engine.isRunning else { return }
            state = .degraded(lost: lost)   // FR-20
            return
        }
        if sync != nil {
            state = .syncing
        } else if let left = testSecondsLeft {
            state = .test(secondsLeft: left)
        } else {
            state = .playing
        }
    }
}
