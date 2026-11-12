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
        check(c.settings.outputB == "bose", "b unchanged")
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
        check(c.state == .degraded(lost: .b), "degraded b: \(c.state)")
        check(engine.isRunning, "still routing")
    }

    test("FR-18 disconnect ends a running test") {
        let (c, engine) = readyController()
        try c.start()
        c.startTest()
        engine.setAlive("jbl", false)
        check(c.testSecondsLeft == nil, "test ended")
        check(c.state == .degraded(lost: .a), "degraded a")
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
        check(c.state == .stopped(.bothLost), "stopped bothLost: \(c.state)")
        check(!engine.isRunning, "capture released")
        check(c.settings.outputA == "jbl" && c.settings.outputB == "bose", "selections kept")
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
        check(c2.settings.outputA == "jbl" && c2.settings.outputB == "bose", "devices restored")
        check(c2.memory(for: .a)?.volume == 0.6, "volume restored")
        check(c2.memory(for: .b)?.delayMs == 140, "delay restored")
        check(c2.settings.channelMode == .mono, "mode restored")
        check(c2.state == .stopped(nil) && !engine2.isRunning, "launches stopped")
    }

    test("settings sanitize bad stored values") {
        var s = KyberSettings()
        s.outputA = "x"; s.outputB = "x"
        var m = DeviceMemory(lastKnownName: "X"); m.volume = 4; m.delayMs = 99999
        s.devices["x"] = m
        let clean = s.sanitized()
        check(clean.outputB == nil, "duplicate removed")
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
