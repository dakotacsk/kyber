import Foundation
import KyberCore
import SyncForgeCore

// Assertion-based tests for kyber.'s app logic. XCTest needs full Xcode; this runs with
// Command Line Tools: `swift run kyber-selftest`. Exits non-zero on any failure.

@MainActor final class FakeEngine: EngineDriving {
    var outputDevices: [OutputDevice]
    var isRunning = false
    var captureFailure: String?
    var captureLevelDb: Float = -30
    var underrunCount: UInt64 = 0
    var failingUIDs: Set<String> = []
    var onChange: (() -> Void)?
    var onReconnected: ((String) -> Void)?
    var onEvent: ((String) -> Void)?
    private(set) var applied: [String: OutputConfig] = [:]
    private(set) var mono = false
    private(set) var masterMuted = false
    private(set) var clickTargets: Set<String>?
    private(set) var clickStarts = 0

    init(devices: [OutputDevice]) { outputDevices = devices }

    var activeOutputUIDs: Set<String> {
        guard isRunning, captureFailure == nil else { return [] }
        return Set(applied.keys.filter { uid in
            outputDevices.first { $0.uid == uid }?.isAlive == true && !failingUIDs.contains(uid)
        })
    }

    func apply(outputs: [String: OutputConfig], mono: Bool) { applied = outputs; self.mono = mono }
    func setRunning(_ on: Bool) { isRunning = on; if !on { clickTargets = nil } }
    func setMasterMuted(_ muted: Bool) { masterMuted = muted }
    func startClicks(uids: Set<String>) { clickTargets = uids; clickStarts += 1 }
    func stopClicks() { clickTargets = nil }
    func shutdown() { isRunning = false }

    // Sync: a millisecond clock the tests move by hand, recorded clicks, a scripted mic.
    var now: UInt64 = 1_000_000
    private(set) var programMuted = false
    private(set) var scheduledClicks: [(uid: String, click: ScheduledClick)] = []
    var micResult: MicMeasurement?
    private(set) var micCancelled = false

    func scheduleClick(uid: String, after seconds: Double, gain: Float) -> ScheduledClick? {
        guard activeOutputUIDs.contains(uid) else { return nil }
        let click = ScheduledClick(host: now + UInt64(seconds * 1000), outputDelayMs: 45 + Double(applied[uid]?.delayMs ?? 0))
        scheduledClicks.append((uid, click))
        return click
    }
    func setProgramMuted(_ muted: Bool) { programMuted = muted }
    func hostNow() -> UInt64 { now }
    func milliseconds(from: UInt64, to: UInt64) -> Double { Double(Int64(bitPattern: to &- from)) }
    func measureWithMicrophone(uids: [String], progress: @escaping (String) -> Void,
                               completion: @escaping (MicMeasurement) -> Void) {
        progress("measuring")
        if let micResult { completion(micResult) }
    }
    func cancelMicrophoneMeasurement() { micCancelled = true }

    func setAlive(_ uid: String, _ alive: Bool) {
        if let i = outputDevices.firstIndex(where: { $0.uid == uid }) { outputDevices[i].isAlive = alive }
        onChange?()
    }
}

@MainActor final class FakeProbe: ProcessProbing {
    var ownExists = true
    var othersPlaying = false
    func ownProcessObjectExists() -> Bool { ownExists }
    func otherProcessIsPlaying() -> Bool { othersPlaying }
}

@MainActor final class FakeVolumes: DeviceVolumeControlling {
    var levels: [String: Double] = [:]
    func hardwareVolume(uid: String) -> Double? { levels[uid] }
    func setHardwareVolume(uid: String, to volume: Double) { levels[uid] = volume }
}

var failures = 0
var passes = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    if condition() { passes += 1 } else { failures += 1; print("  FAIL \(message) (\(file):\(line))") }
}

let jbl = OutputDevice(uid: "jbl", name: "JBL Flip 6", isAlive: true, sampleRate: 48000, isBluetooth: true)
let bose = OutputDevice(uid: "bose", name: "Bose SoundLink Flex", isAlive: true, sampleRate: 44100, isBluetooth: true)
let mac = OutputDevice(uid: "mac", name: "MacBook Pro Speakers", isAlive: true, sampleRate: 48000, isBluetooth: false)

@MainActor func makeController(_ engine: FakeEngine, probe: FakeProbe? = nil, suite: String = UUID().uuidString)
    -> (KyberController, SettingsStore, UserDefaults) {
    let probe = probe ?? FakeProbe()
    let defaults = UserDefaults(suiteName: "kyber.selftest.\(suite)")!
    let store = SettingsStore(defaults: defaults)
    let c = KyberController(engine: engine, store: store, log: nil, probe: probe, runsTimers: false)
    return (c, store, defaults)
}

@MainActor func readyController(probe: FakeProbe? = nil) -> (KyberController, FakeEngine) {
    let engine = FakeEngine(devices: [jbl, bose, mac])
    let (c, _, _) = makeController(engine, probe: probe)
    try! c.assign("jbl", to: .a)
    try! c.assign("bose", to: .b)
    return (c, engine)
}

@MainActor func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("  FAIL threw \(error)") }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
}

@MainActor func runAll() {
    test("FR-2 same device can't be picked twice") {
        let (c, _) = readyController()
        do { try c.assign("jbl", to: .b); check(false, "expected sameDevice") }
        catch { check(error as? KyberError == .sameDevice, "sameDevice error") }
        check(c.settings.uid(for: .b) == "bose", "b unchanged")
    }

    test("FR-10 new device defaults to 25 % and v² taper gives -24 dB") {
        let (c, _) = readyController()
        check(c.memory(for: .a)?.volume == 0.25, "default volume")
        let db = SyncMath.linearToDb(SyncMath.sliderGain(0.25))
        check(abs(db - (-24.08)) < 0.1, "25% is about -24 dB, got \(db)")
    }

    test("FR-5 play disabled until both speakers chosen and connected") {
        let engine = FakeEngine(devices: [jbl, bose])
        let (c, _, _) = makeController(engine)
        check(c.notReadyReason == "choose speaker a", "reason a")
        try c.assign("jbl", to: .a)
        check(c.notReadyReason == "choose speaker b", "reason b")
        try c.assign("bose", to: .b)
        engine.setAlive("bose", false)
        check(c.notReadyReason == "Bose SoundLink Flex is off", "reason off: \(c.notReadyReason ?? "nil")")
        do { try c.start(); check(false, "start should throw") } catch {}
        check(!engine.isRunning, "engine not started")
    }

    test("FR-6 start routes both outputs with their settings") {
        let (c, engine) = readyController()
        c.setDelay(120, side: .a)
        c.flushPendingConfig()
        try c.start()
        check(c.state == .playing, "playing")
        check(engine.isRunning, "engine running")
        check(engine.applied["jbl"]?.delayMs == 120, "a delay 120")
        check(engine.applied["bose"]?.volume == 0.25, "b volume")
        check(engine.applied.count == 2, "exactly two outputs")
    }

    test("FR-9 start aborts when kyber. can't be excluded") {
        let probe = FakeProbe()
        probe.ownExists = false
        let (c, engine) = readyController(probe: probe)
        do { try c.start(); check(false, "should throw") } catch { check(error as? KyberError == .exclusionFailed, "exclusionFailed") }
        check(!engine.isRunning, "no capture created")
        check(c.state == .error(.exclusionFailed), "error state")
    }

    test("output start failure stops everything") {
        let (c, engine) = readyController()
        engine.failingUIDs = ["bose"]
        do { try c.start(); check(false, "should throw") } catch {}
        check(!engine.isRunning, "engine stopped")
        check(c.state == .error(.outputFailed("Bose SoundLink Flex")), "outputFailed: \(c.state)")
    }

    test("FR-10/12/13 controls clamp and stay independent") {
        let (c, engine) = readyController()
        try c.start()
        c.setVolume(1.7, side: .a)
        c.setDelay(5000, side: .b)
        c.setDelay(-3, side: .a)
        c.setMuted(true, side: .b)
        c.flushPendingConfig()
        check(engine.applied["jbl"]?.volume == 1, "volume clamped to 1")
        check(engine.applied["bose"]?.volume == 0.25, "b volume untouched")
        check(engine.applied["bose"]?.delayMs == 1000, "delay clamped to 1000")
        check(engine.applied["jbl"]?.delayMs == 0, "delay clamped to 0")
        check(engine.applied["bose"]?.muted == true && engine.applied["jbl"]?.muted == false, "mute independent")
        c.nudgeDelay(-1, side: .b)
        c.flushPendingConfig()
        check(engine.applied["bose"]?.delayMs == 999, "nudge -1")
    }

    test("FR-15 mono applies to both outputs") {
        let (c, engine) = readyController()
        c.setChannelMode(.mono)
        check(engine.mono, "engine mono")
        check(c.settings.channelMode == .mono, "setting saved")
    }

    test("FR-12 mute all reaches the engine") {
        let (c, engine) = readyController()
        c.setMuteAll(true)
        check(engine.masterMuted, "master muted")
    }

    test("FR-16/18 test sound counts down from 30 and stops") {
        let (c, engine) = readyController()
        try c.start()
        c.startTest()
        check(c.state == .test(secondsLeft: 30), "test 30: \(c.state)")
        check(engine.clickTargets == ["jbl", "bose"], "clicks on both")
        for _ in 0..<29 { c.tick() }
        check(c.state == .test(secondsLeft: 1), "test 1: \(c.state)")
        c.tick()
        check(c.state == .playing, "back to playing")
        check(engine.clickTargets == nil, "clicks stopped")
    }

    test("FR-16 test from stopped is a test-only session") {
        let (c, engine) = readyController()
        c.startTest()
        check(engine.isRunning, "engine started for the test")
        c.stopTest()
        check(!engine.isRunning, "engine stopped after the test")
        check(c.state == .stopped(nil), "stopped")
    }

    test("FR-17 volume change during test refreshes clicks") {
        let (c, engine) = readyController()
        c.startTest()
        let starts = engine.clickStarts
        c.setMuted(true, side: .a)
        check(engine.clickStarts == starts + 1, "clicks restarted with new gain")
    }

    test("FR-20 one speaker drops, the other keeps playing") {
        let (c, engine) = readyController()
        try c.start()
        engine.setAlive("bose", false)
        check(c.state == .degraded(lost: [.b]), "degraded b: \(c.state)")
        check(engine.isRunning, "still routing")
    }

    test("FR-18 disconnect ends a running test") {
        let (c, engine) = readyController()
        try c.start()
        c.startTest()
        engine.setAlive("jbl", false)
        check(c.testSecondsLeft == nil, "test ended")
        check(c.state == .degraded(lost: [.a]), "degraded a")
    }

    test("FR-21 returning speaker shows check timing until dismissed") {
        let (c, engine) = readyController()
        try c.start()
        engine.setAlive("bose", false)
        engine.setAlive("bose", true)
        engine.onReconnected?("bose")
        check(c.state == .playing, "playing again")
        check(c.timingNotice == [.b], "notice b")
        c.setDelay(10, side: .b)
        check(c.timingNotice.isEmpty, "editing delay clears notice")
    }

    test("FR-22 both drop: stop and keep selections") {
        let (c, engine) = readyController()
        try c.start()
        engine.setAlive("jbl", false)
        engine.setAlive("bose", false)
        check(c.state == .stopped(.allLost), "stopped allLost: \(c.state)")
        check(!engine.isRunning, "capture released")
        check(c.settings.slots == ["jbl", "bose"], "selections kept")
    }

    test("FR-22 capture failure stops") {
        let (c, engine) = readyController()
        try c.start()
        engine.captureFailure = "tap died"
        engine.onChange?()
        check(!engine.isRunning, "stopped")
        check(c.state == .error(.captureFailed("tap died")), "error: \(c.state)")
    }

    test("FR-23 sleep stops and nothing restarts") {
        let (c, engine) = readyController()
        try c.start()
        c.startTest()
        c.handleSleep()
        check(c.state == .stopped(.sleep), "paused for sleep")
        check(!engine.isRunning && engine.clickTargets == nil, "engine and test off")
        engine.onChange?()   // wake: device list refresh
        check(!engine.isRunning, "still off after wake")
    }

    test("FR-24 silent capture while others play -> permission error") {
        let probe = FakeProbe()
        let (c, engine) = readyController(probe: probe)
        try c.start()
        engine.captureLevelDb = -120
        probe.othersPlaying = false
        for _ in 0..<5 { c.tick() }
        check(c.state == .playing, "silence alone is fine")
        probe.othersPlaying = true
        c.tick(); c.tick()
        check(c.state == .playing, "not yet after 2 s")
        c.tick()
        check(c.state == .error(.permissionBlocked), "blocked after 3 s: \(c.state)")
        check(!engine.isRunning, "routing stopped so the Mac isn't left muted")
    }

    test("FR-26/27 settings persist and launch stopped") {
        let engine = FakeEngine(devices: [jbl, bose])
        let suite = UUID().uuidString
        let (c, store, _) = makeController(engine, suite: suite)
        try c.assign("jbl", to: .a)
        try c.assign("bose", to: .b)
        c.setVolume(0.6, side: .a)
        c.setDelay(140, side: .b)
        c.setChannelMode(.mono)
        try c.start()
        store.saveNow()
        let engine2 = FakeEngine(devices: [jbl, bose])
        let (c2, _, _) = makeController(engine2, suite: suite)
        check(c2.settings.slots == ["jbl", "bose"], "devices restored")
        check(c2.memory(for: .a)?.volume == 0.6, "volume restored")
        check(c2.memory(for: .b)?.delayMs == 140, "delay restored")
        check(c2.settings.channelMode == .mono, "mode restored")
        check(c2.state == .stopped(nil) && !engine2.isRunning, "launches stopped")
    }

    test("settings sanitize bad stored values") {
        var s = KyberSettings()
        s.slots = ["x", "x", "y", "z", "w", "v"]
        var m = DeviceMemory(lastKnownName: "X"); m.volume = 4; m.delayMs = 99999
        s.devices["x"] = m
        let clean = s.sanitized()
        check(clean.slots == ["x", nil, "y", "z"], "duplicate removed, at most 4: \(clean.slots)")
        var short = KyberSettings(); short.slots = ["x"]
        check(short.sanitized().slots.count == 2, "at least 2 slots")
        check(clean.devices["x"]?.volume == 1 && clean.devices["x"]?.delayMs == 1000, "clamped")
    }

    test("speaker turned down in macOS is flagged and can be raised") {
        let engine = FakeEngine(devices: [jbl, bose, mac])
        let volumes = FakeVolumes()
        volumes.levels = ["jbl": 0.08, "bose": 0.9, "mac": 0]
        let store = SettingsStore(defaults: UserDefaults(suiteName: "kyber.selftest.\(UUID().uuidString)")!)
        let c = KyberController(engine: engine, store: store, log: nil, probe: FakeProbe(), volumes: volumes,
                                runsTimers: false)
        check(c.lowHardwareVolume.isEmpty, "nothing flagged before a speaker is chosen")
        try c.assign("jbl", to: .a)
        try c.assign("bose", to: .b)
        check(c.lowHardwareVolume == [.a: 0.08], "only a is low, got \(c.lowHardwareVolume)")
        c.raiseHardwareVolume(.a)
        check(volumes.levels["jbl"] == KyberController.raisedHardwareVolume, "raised to 50%")
        check(c.lowHardwareVolume.isEmpty, "flag cleared")
        try c.assign("mac", to: .b)
        check(c.lowHardwareVolume[.b] == 0, "muted speaker flagged as 0")
        volumes.levels["mac"] = 0.6
        c.tick()
        check(c.lowHardwareVolume.isEmpty, "change made elsewhere picked up on tick")
        volumes.levels["jbl"] = 0.1
        engine.setAlive("jbl", false)
        check(c.lowHardwareVolume[.a] == nil, "disconnected speaker not flagged")
    }

    test("play raises speakers left low in macOS, then leaves them alone") {
        let engine = FakeEngine(devices: [jbl, bose, mac])
        let volumes = FakeVolumes()
        volumes.levels = ["jbl": 0.08, "bose": 0, "mac": 0.1]
        let store = SettingsStore(defaults: UserDefaults(suiteName: "kyber.selftest.\(UUID().uuidString)")!)
        let c = KyberController(engine: engine, store: store, log: nil, probe: FakeProbe(), volumes: volumes,
                                runsTimers: false)
        try c.assign("jbl", to: .a)
        try c.assign("bose", to: .b)
        try c.start()
        check(volumes.levels["jbl"] == 0.5 && volumes.levels["bose"] == 0.5, "both raised to 50%")
        check(volumes.levels["mac"] == 0.1, "unchosen speaker untouched")
        check(c.lowHardwareVolume.isEmpty, "no warning after raise")
        volumes.levels["jbl"] = 0.05
        c.tick()
        check(volumes.levels["jbl"] == 0.05, "user's later change kept")
        check(c.lowHardwareVolume[.a] == 0.05, "and flagged")
    }

    test("schema 1 settings migrate to slots") {
        let old = #"{"schemaVersion":1,"outputA":"jbl","outputB":"bose","channelMode":"mono","devices":{}}"#
        let s = try JSONDecoder().decode(KyberSettings.self, from: Data(old.utf8)).sanitized()
        check(s.slots == ["jbl", "bose"], "slots from a/b: \(s.slots)")
        check(s.channelMode == .mono && s.schemaVersion == 2, "mode kept, schema bumped")
        let round = try JSONDecoder().decode(KyberSettings.self, from: JSONEncoder().encode(s))
        check(round == s, "round trip")
    }

    test("add and remove speakers: 2 to 4 slots, letters shift up") {
        let (c, engine) = readyController()
        c.addSpeaker()
        check(c.sides == [.a, .b, .c], "c added")
        check(c.notReadyReason == "choose speaker c", "empty c blocks play: \(c.notReadyReason ?? "nil")")
        try c.assign("mac", to: .c)
        check(c.canStart, "ready with three")
        do { try c.assign("jbl", to: .c); check(false, "expected sameDevice") }
        catch { check(error as? KyberError == .sameDevice, "jbl already on a") }
        c.addSpeaker(); c.addSpeaker()
        check(c.sides.count == 4, "never more than four")
        c.removeSpeaker(.d)
        try c.start()
        check(Set(engine.applied.keys) == ["jbl", "bose", "mac"], "three outputs routed")
        c.removeSpeaker(.b)
        check(c.settings.slots == ["jbl", "mac"], "c moved up to b: \(c.settings.slots)")
        check(Set(engine.applied.keys) == ["jbl", "mac"], "bose released")
        c.removeSpeaker(.b)
        check(c.sides.count == 2, "never fewer than two")
    }

    test("FR-20 with three speakers, one lost keeps the others") {
        let (c, engine) = readyController()
        c.addSpeaker()
        try c.assign("mac", to: .c)
        try c.start()
        engine.setAlive("mac", false)
        check(c.state == .degraded(lost: [.c]), "c lost: \(c.state)")
        engine.setAlive("jbl", false)
        check(c.state == .degraded(lost: [.a, .c]), "a and c lost")
        engine.setAlive("bose", false)
        check(c.state == .stopped(.allLost), "all lost stops")
    }

    test("sync delays line everything up with the slowest device") {
        let d = KyberSync.delays(latencies: [.a: 150, .b: 280, .c: 40])
        check(d == [.a: 130, .b: 0, .c: 240], "delays: \(d)")
        check(KyberSync.delays(latencies: [.a: 0, .b: 1500]) == [.a: 1000, .b: 0], "clamped to 1 s")
    }

    test("tap sync bookkeeping: window, misses, uneven taps") {
        var t = TapSync(order: [.a, .b])
        check(!t.record(lagMs: 40), "too early is a guess")
        check(!t.record(lagMs: 2000), "too late is a miss")
        for lag in [300.0, 310, 290, 305, 295, 300, 310, 300] { _ = t.record(lagMs: lag); t.clickDone() }
        check(t.current == .b, "moves to b after 8 clicks")
        for lag in [200.0, 600, 150, 700, 250, 650] { _ = t.record(lagMs: lag); t.clickDone() }
        t.clickDone(); t.clickDone()
        check(t.isFinished, "done")
        let (lat, fail) = t.latencies()
        check(lat[.a] == 300, "a median 300: \(lat)")
        check(fail[.b] == "taps were uneven", "b too spread: \(fail)")
        var few = TapSync(order: [.a])
        for _ in 0..<8 { few.clickDone() }
        check(few.latencies().failures[.a] == "only 0 of 8 taps", "no taps fails")
    }

    test("tap sync measures each device and sets delays") {
        let (c, engine) = readyController()
        c.addSpeaker()
        try c.assign("mac", to: .c)
        c.setDelay(500, side: .a)   // existing delays are subtracted, so they don't skew the result
        c.flushPendingConfig()
        var queue: [@MainActor () -> Void] = []
        c.schedule = { _, work in queue.append(work) }
        c.randomGap = { 1.5 }
        c.startTapSync()
        check(c.state == .syncing && engine.isRunning, "syncing in a temporary session: \(c.state)")
        check(engine.programMuted, "program muted during sync")
        let device = ["jbl": 150.0, "bose": 280.0, "mac": 40.0]   // true output latency per device
        let reaction = [210.0, 190, 205, 200, 195, 220, 200, 185]
        var clicks = 0
        while c.isSyncing, clicks < 40 {
            guard let (uid, click) = engine.scheduledClicks.last else { break }
            let lag = click.outputDelayMs + device[uid]! + reaction[clicks % reaction.count]
            engine.now = click.host + UInt64(lag)
            c.tap()
            clicks += 1
            let pending = queue; queue = []
            pending.forEach { $0() }
        }
        check(clicks == 24, "8 clicks on each of 3 devices: \(clicks)")
        check(!c.isSyncing && c.syncFailure == nil, "finished: \(c.syncFailure ?? "")")
        check(c.memory(for: .a)?.delayMs == 130 && c.memory(for: .b)?.delayMs == 0 && c.memory(for: .c)?.delayMs == 240,
              "delays a 130 b 0 c 240: \(c.sides.map { c.memory(for: $0)?.delayMs ?? -1 })")
        check(c.lastSync?.method == .tap, "marked synced by tap")
        check(!engine.programMuted && !engine.isRunning && c.state == .stopped(nil), "session ended, audio back")
        c.setDelay(131, side: .a)
        check(c.lastSync == nil, "editing a delay drops the synced mark")
    }

    test("tap sync with no taps fails without touching delays") {
        let (c, engine) = readyController()
        c.setDelay(70, side: .b)
        var queue: [@MainActor () -> Void] = []
        c.schedule = { _, work in queue.append(work) }
        c.randomGap = { 1.5 }
        try c.start()
        c.startTapSync()
        var steps = 0
        while c.isSyncing, steps < 40 {
            let pending = queue; queue = []
            pending.forEach { $0() }   // every click expires
            steps += 1
        }
        check(engine.scheduledClicks.count == 16, "16 clicks played: \(engine.scheduledClicks.count)")
        check(c.syncFailure == "a: only 0 of 8 taps · try again", "failure: \(c.syncFailure ?? "nil")")
        check(c.memory(for: .b)?.delayMs == 70, "delay unchanged")
        check(c.state == .playing && engine.isRunning, "already-playing session keeps playing")
    }

    test("speaker lost during sync ends it") {
        let (c, engine) = readyController()
        c.schedule = { _, _ in }
        c.startTapSync()
        engine.setAlive("bose", false)
        check(!c.isSyncing, "sync ended")
        check(c.syncFailure == "Bose SoundLink Flex dropped during sync", "reason: \(c.syncFailure ?? "nil")")
        check(!engine.programMuted, "program unmuted")
    }

    test("mic sync applies measured latencies, or reports who wasn't heard") {
        let (c, engine) = readyController()
        engine.micResult = MicMeasurement(latencies: ["jbl": 210, "bose": 95])
        c.startMicSync()
        check(c.memory(for: .a)?.delayMs == 0 && c.memory(for: .b)?.delayMs == 115, "b waits 115 ms")
        check(c.lastSync?.method == .mic && c.syncFailure == nil, "synced by mic")
        check(!engine.isRunning, "temporary session ended")
        engine.micResult = MicMeasurement(latencies: ["jbl": 210], failures: ["bose": "No test signal detected."])
        c.startMicSync()
        check(c.syncFailure == "mic couldn't hear b · try tap", "failure: \(c.syncFailure ?? "nil")")
        check(c.memory(for: .b)?.delayMs == 115, "delays untouched")
        engine.micResult = MicMeasurement(error: "Microphone access was denied.")
        c.startMicSync()
        check(c.syncFailure == "mic: microphone access was denied.", "permission: \(c.syncFailure ?? "nil")")
    }

    test("a sync saves each device's lag, and a new mix uses them") {
        let (c, engine) = readyController()
        engine.micResult = MicMeasurement(latencies: ["jbl": 210, "bose": 95])
        c.startMicSync()
        check(c.memory(for: .a)?.lag(.mic) == 210 && c.memory(for: .b)?.lag(.mic) == 95, "lags saved")
        // mac has no saved lag yet: swapping it in leaves delays alone
        try c.assign("mac", to: .b)
        check(c.lastSync == nil && c.memory(for: .a)?.delayMs == 0, "no profile, no change")
        // back to the measured pair: delays come from the saved lags, no sync needed
        c.setDelay(0, side: .b)
        try c.assign("bose", to: .b)
        check(c.memory(for: .b)?.delayMs == 115, "b from saved lags: \(c.memory(for: .b)?.delayMs ?? -1)")
        check(c.lastSync?.fromSavedLags == true && c.lastSync?.method == .mic, "marked saved · mic")
        c.setDelay(120, side: .b)
        check(c.lastSync == nil, "hand edit drops the mark")
        check(c.memory(for: .b)?.lag(.mic) == 95, "but keeps the saved lag")
        c.forgetSavedLag(.b)
        check(c.memory(for: .b)?.lags.isEmpty == true, "forgotten")
    }

    test("saved lags only combine when one method covers every device") {
        var tapOnly = DeviceMemory(lastKnownName: "a"); tapOnly.lags = ["tap": 400]
        var micOnly = DeviceMemory(lastKnownName: "b"); micOnly.lags = ["mic": 90]
        var both = DeviceMemory(lastKnownName: "c"); both.lags = ["tap": 350, "mic": 120]
        check(KyberSync.savedMethod(for: [tapOnly, micOnly]) == nil, "tap vs mic don't mix")
        check(KyberSync.savedMethod(for: [tapOnly, both]) == .tap, "shared tap")
        check(KyberSync.savedMethod(for: [micOnly, both]) == .mic, "shared mic")
        var both2 = both; both2.lags = ["tap": 300, "mic": 60]
        check(KyberSync.savedMethod(for: [both, both2]) == .mic, "mic preferred when both")
    }

    test("device memory saved before lags still loads") {
        let old = #"{"lastKnownName":"JBL","volume":0.5,"muted":false,"delayMs":40}"#
        let m = try JSONDecoder().decode(DeviceMemory.self, from: Data(old.utf8))
        check(m.delayMs == 40 && m.lags.isEmpty, "decoded with no lags")
        var bad = m; bad.lags = ["tap": .nan, "mic": 80, "x": 3]
        check(bad.sanitized().lags == ["mic": 80], "bad lags dropped")
    }

    test("FR-37 save a setup and apply it later, with its levels and delays") {
        let (c, engine) = readyController()
        c.setVolume(0.6, side: .a)
        c.setDelay(120, side: .b)
        c.setChannelMode(.mono)
        let room = try c.saveSetup(named: "  living room ")
        check(room.name == "living room" && room.slots == ["jbl", "bose"], "saved: \(room)")
        check(c.currentSetup?.id == room.id && !c.differs(from: room), "current matches")
        try c.assign("mac", to: .b)
        c.setVolume(0.9, side: .a)
        c.setChannelMode(.stereo)
        check(c.currentSetup == nil, "no longer the setup")
        c.applySetup(room.id)
        check(c.settings.slots == ["jbl", "bose"], "slots back: \(c.settings.slots)")
        check(c.memory(for: .a)?.volume == 0.6 && c.memory(for: .b)?.delayMs == 120, "values back")
        check(c.settings.channelMode == .mono && engine.mono, "mode back")
        check(engine.applied["bose"]?.delayMs == 120 && engine.applied["mac"] == nil, "engine follows")
        check(c.currentSetup?.id == room.id, "current again")
        c.setDelay(130, side: .b)
        check(c.currentSetup?.id == room.id && c.differs(from: room), "edited, same devices")
        try c.updateSetup(room.id)
        check(c.settings.setups[0].devices["bose"]?.delayMs == 130 && !c.differs(from: c.settings.setups[0]), "updated")
    }

    test("FR-37 setups need a name and every slot; names are unique") {
        let engine = FakeEngine(devices: [jbl, bose, mac])
        let (c, _, _) = makeController(engine)
        try c.assign("jbl", to: .a)
        do { try c.saveSetup(named: "desk"); check(false, "expected incomplete") }
        catch { check(error as? SetupError == .incomplete, "incomplete") }
        try c.assign("bose", to: .b)
        do { try c.saveSetup(named: "   "); check(false, "expected noName") }
        catch { check(error as? SetupError == .noName, "noName") }
        let desk = try c.saveSetup(named: "desk")
        try c.assign("mac", to: .b)
        let again = try c.saveSetup(named: "Desk")
        check(c.settings.setups.count == 1 && again.id == desk.id && again.slots == ["jbl", "mac"], "same name replaces")
        let tv = try c.saveSetup(named: "tv")
        do { try c.renameSetup(tv.id, to: "DESK"); check(false, "expected nameTaken") }
        catch { check(error as? SetupError == .nameTaken, "nameTaken") }
        try c.renameSetup(tv.id, to: "tv + aids")
        c.moveSetup(tv.id, by: -1)
        check(c.settings.setups.map(\.name) == ["tv + aids", "Desk"], "renamed and moved: \(c.settings.setups.map(\.name))")
        c.deleteSetup(desk.id)
        check(c.settings.setups.map(\.name) == ["tv + aids"], "deleted")
    }

    test("FR-37 applying a setup with a device away shows it off, and plays on the rest") {
        let (c, engine) = readyController()
        c.addSpeaker()
        try c.assign("mac", to: .c)
        let three = try c.saveSetup(named: "three")
        c.removeSpeaker(.c)
        try c.start()
        engine.setAlive("mac", false)
        c.applySetup(three.id)
        check(c.sides == [.a, .b, .c] && c.settings.uid(for: .c) == "mac", "c back in its slot")
        check(c.state == .degraded(lost: [.c]), "plays on a and b: \(c.state)")
        c.schedule = { _, _ in }
        engine.setAlive("mac", true)
        c.startTapSync()
        let before = c.settings.slots
        c.applySetup(three.id)
        check(c.isSyncing && c.settings.slots == before, "ignored during a sync")
    }

    test("FR-38 device profiles: list, rename, forget lags, forget device") {
        let (c, _) = readyController()
        try c.assign("mac", to: .b)   // bose is remembered but not in a slot
        let desk = try c.saveSetup(named: "desk")
        let profiles = c.deviceProfiles
        check(profiles.map(\.uid) == ["jbl", "mac", "bose"], "slots first, then the rest: \(profiles.map(\.uid))")
        check(profiles[0].side == .a && profiles[0].setups == ["desk"] && profiles[2].side == nil, "slot and setups")
        c.renameDevice("jbl", to: " kitchen ")
        check(c.name(for: .a) == "kitchen" && c.memory(for: .a)?.nickname == "kitchen", "nickname shown")
        check(c.deviceProfiles[0].systemName == "JBL Flip 6", "system name kept")
        c.renameDevice("jbl", to: "")
        check(c.name(for: .a) == "JBL Flip 6", "empty clears the nickname")
        do { try c.forgetDevice("jbl"); check(false, "expected in use") }
        catch { check(error as? SetupError == .deviceInUse(.a), "in use as a") }
        try c.forgetDevice("bose")
        check(c.settings.devices["bose"] == nil && c.deviceProfiles.count == 2, "bose forgotten")
        c.applySetup(desk.id)
        check(c.settings.devices["mac"] != nil, "setup still applies")
    }

    test("FR-38 forgetting a device's lags by uid") {
        let (c, engine) = readyController()
        engine.micResult = MicMeasurement(latencies: ["jbl": 210, "bose": 95])
        c.startMicSync()
        check(c.memory(for: .a)?.lag(.mic) == 210, "lag saved")
        c.forgetLags("jbl")
        check(c.memory(for: .a)?.lags.isEmpty == true && c.memory(for: .b)?.lag(.mic) == 95, "only jbl forgotten")
    }

    test("setups and nicknames survive saving, and old settings load without them") {
        let engine = FakeEngine(devices: [jbl, bose])
        let suite = UUID().uuidString
        let (c, store, _) = makeController(engine, suite: suite)
        try c.assign("jbl", to: .a)
        try c.assign("bose", to: .b)
        c.renameDevice("bose", to: "porch")
        let porch = try c.saveSetup(named: "porch")
        store.saveNow()
        let (c2, _, _) = makeController(FakeEngine(devices: [jbl, bose]), suite: suite)
        check(c2.settings.setups == [porch], "setup restored")
        check(c2.name(for: .b) == "porch", "nickname restored")
        let old = #"{"schemaVersion":2,"slots":["jbl","bose"],"channelMode":"stereo","devices":{"jbl":{"lastKnownName":"JBL"}}}"#
        let s = try JSONDecoder().decode(KyberSettings.self, from: Data(old.utf8)).sanitized()
        check(s.setups.isEmpty && s.devices["jbl"]?.nickname == nil, "older file loads")
        var bad = KyberSettings()
        bad.setups = [Setup(name: "x", slots: ["a"], channelMode: .stereo, devices: [:]),
                      Setup(name: "ok", slots: ["a", "b"], channelMode: .stereo, devices: [:]),
                      Setup(name: "OK", slots: ["c", "d"], channelMode: .stereo, devices: [:])]
        check(bad.sanitized().setups.map(\.name) == ["ok"], "bad and duplicate setups dropped")
    }

    test("swapping a speaker keeps each device's own memory") {
        let (c, _) = readyController()
        c.setVolume(0.8, side: .b)
        try c.assign("mac", to: .b)
        check(c.memory(for: .b)?.volume == 0.25, "mac starts at default")
        try c.assign("bose", to: .b)
        check(c.memory(for: .b)?.volume == 0.8, "bose remembered")
    }
}

MainActor.assumeIsolated { runAll() }
print("\n\(passes) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
