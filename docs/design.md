# kyber. system design

kyber. is a SwiftUI menu-bar app that routes system audio to two to four outputs, on top of the MIT-licensed [SyncForge](https://github.com/alexandrustefan/syncforge)
engine, vendored in `Vendor/SyncForgeKit`. The engine's C real-time layer and Swift device layer are kept
almost as they are. kyber. adds a controller that enforces two outputs, its own settings store and log,
and the interface. Requirement IDs refer to [requirements.md](requirements.md).

## Architecture

```mermaid
flowchart LR
  subgraph UI["Sources/Kyber · SwiftUI, main thread"]
    MB[MenuBarContent]
    MW[MainWindowView]
    SA[ChannelStripView a…d]
    SP[SyncPanel]
  end
  subgraph Core["Sources/KyberCore · @MainActor"]
    KC[KyberController]
    SS[SettingsStore]
    DL[DiagnosticsLog]
    PP[SystemProcessProbe]
    DV[SystemDeviceVolume]
    AD[SyncForgeEngineAdapter]
  end
  subgraph Engine["Vendor/SyncForgeKit"]
    SE[SyncEngine]
    DM[AudioDeviceManager]
    CAP[SystemAudioCapture]
    RING[SourceRing]
    CAL[CalibrationEngine]
    RA[OutputRenderer a…d]
  end
  UI --> KC
  KC --> SS & DL & PP & DV & AD
  AD --> SE
  AD --> CAL
  SE --> DM & CAP & RA
  CAP --> RING --> RA
```

### Signal path

```
system playback → process tap (excludes kyber.) → source ring → renderer per slot → device
```

Each renderer reads the ring at `T − delay`, resamples to its device's rate with drift correction, applies
channel mode, gain and mute, fades, limits and clips, then writes to the device. SyncForge's EQ stages are
set flat. Drift correction keeps each Bluetooth clock on the shared timeline, but it can't see inside a
speaker's own buffer, so timing stays manual (FR-25).

### Threads

| Thread | Runs | Talks to others by |
|---|---|---|
| Main | SwiftUI, `KyberController`, settings, the 1 Hz tick | Calls the engine's control API |
| Engine control | Device listeners, start/stop, stats | Writes parameters with single-writer seqlocks |
| Capture IOProc | Tap input into the ring | Relaxed atomics for counters |
| Renderer IOProc ×N | One per device (2–4), C only | Reads parameter snapshots, never waits |

## Components

| Component | File | Responsibility |
|---|---|---|
| `KyberController` | `KyberCore/KyberController.swift` | Owns `RoutingState`. Enforces 2–4 distinct outputs. Runs tap and mic sync. Maps settings to engine profiles. Runs start/stop, test, recovery, the sleep observer and the 1 Hz tick (test countdown, permission heuristic, underrun logging, macOS volume check). |
| `EngineDriving` / `SyncForgeEngineAdapter` | `KyberCore/EngineDriving.swift` | The only code that touches `SyncEngine`. In-memory profile store, manual delay mode, flat EQ, 1 s max delay, 2 s reconnect fade. Filters private, virtual and aggregate devices out of the list. A fake engine implements the same protocol for tests. |
| `SettingsStore` | `KyberCore/SettingsStore.swift` | JSON `KyberSettings` in UserDefaults (`kyber.settings`), saved 0.5 s after the last change. Values are clamped on load. |
| `TapSync`, `KyberSync` | `KyberCore/Sync.swift` | Tap bookkeeping (accept window, per-device medians, spread check) and the delay formula, free of timers so tests drive them directly. |
| `SystemProcessProbe` | `KyberCore/ProcessProbe.swift` | Resolves kyber.'s own Core Audio process object (FR-9) and reports whether another process is playing (FR-24). |
| `SystemDeviceVolume` | `KyberCore/DeviceVolume.swift` | Reads and sets each output's macOS volume and mute (FR-11). |
| `DiagnosticsLog` | `KyberCore/DiagnosticsLog.swift` | `os.Logger` plus `~/Library/Logs/kyber/kyber.log`, rotated at 512 KB with one backup. Events only, never audio. |
| `SystemAudioCapture` | SyncForge, changed | Global stereo tap excluding kyber., `muteBehavior = .mutedWhenTapped`, private aggregate device. Throws if kyber.'s process object can't be resolved. |
| `CalibrationEngine` | SyncForge | Mic sync. kyber. runs it with `apply`, `autoEQ`, `verify` and level matching off and reads the measured latencies. |
| `SourceRing`, `OutputRenderer` | SyncForge | Shared timeline ring; per-device IOProc with delay read, resampler, drift servo, gain, fade, limiter. |

Local changes to the engine are listed in [`Vendor/SyncForgeKit/UPSTREAM.md`](../Vendor/SyncForgeKit/UPSTREAM.md).
SyncForge's Live Sync and AutoEQ are compiled but never called.

## Behavior

### States

```mermaid
stateDiagram-v2
  [*] --> Stopped
  Stopped --> Playing: play (both ready)
  Stopped --> Error: exclusion or output failure
  Playing --> Degraded: one speaker lost
  Degraded --> Playing: speaker returns (2 s fade, check timing)
  Degraded --> Stopped: other speaker lost
  Playing --> Test: test
  Stopped --> Test: test (test-only session)
  Playing --> Syncing: tap or mic sync
  Stopped --> Syncing: sync (temporary session)
  Syncing --> Playing: done, failed or cancelled
  Syncing --> Degraded: device lost
  Test --> Playing: 30 s or stop test
  Playing --> Stopped: stop, sleep, capture failure
  Playing --> Error: permission blocked
  Error --> Stopped: dismissed
```

### Start

1. Check two distinct, alive device UIDs. Otherwise stay stopped and say what's missing (FR-5).
2. Resolve kyber.'s process object. If it's unknown, fail with "exclusion" (FR-9).
3. Raise any chosen speaker that is below 25% or muted in macOS to 50% (FR-11).
4. Push both output profiles and the master mute to the engine, then enable it. The engine creates the
   renderers, the tap and its private aggregate. macOS asks for System Audio Recording the first time.
5. If capture failed or either output isn't active, disable the engine and report which one.
6. State becomes playing.

Stop disables the engine: the tap is destroyed so normal playback returns, then the renderers fade out.

### Recovery

| Event | Detected by | Response | FR |
|---|---|---|---|
| One speaker drops | Device not alive | Keep the other, set degraded, end any test. | 20 |
| Speaker returns | Engine reconnect callback | Fade in over 2 s, show check timing. | 21 |
| Both drop | Both not alive | Stop and release the tap. | 22 |
| Capture fails | Engine capture failure | Stop with a message. | 22 |
| Permission blocked | Tap at ≤ −119 dB for 3 s while another process plays | Stop, show the permission banner. | 24 |
| Sleep | `NSWorkspace.willSleepNotification` | Stop, including any test. | 23 |
| Quit | `applicationWillTerminate` | Save settings, shut the engine down. On a kill, macOS removes the private tap. | NFR-6 |

### Sync

Every device has latency kyber. can't see: Bluetooth buffering, the speaker's own DSP, a hearing aid's
processing. A sync measures it and sets each delay to `slowest − own`, so the slowest device gets 0 ms.

**Tap.** For each slot in turn, `scheduleClick` places one click on that output's timeline 1.3–2.6 s
ahead (random, so the listener reacts instead of tapping along to a beat) and returns the click's host
time plus the delay the output adds before it plays (`base + applied delay`). On a tap (pointer down or
space) the lag is `now − click − output delay`, which leaves device latency plus reaction time. Taps
outside 80 ms–1.5 s are ignored; a click with no tap expires after its window. Eight clicks per device,
median per device, fail below 5 taps or above 60 ms spread. Reaction time is common to all devices and
cancels in `slowest − own`.

**Mic.** `CalibrationEngine.run(outputs:)` plays chirps one output at a time, then interleaved, recorded
by the built-in microphone, and reports latency beyond each output's applied delay. The microphone's own
delay is common to all outputs and cancels. Hearing aids and earbuds can't be heard by the Mac's mic, so
they need tap sync.

**Saved lags.** Each successful sync stores every device's measured lag in its `DeviceMemory.lags`
under the method (`tap` or `mic`). Lags from different methods aren't comparable (reaction time vs.
microphone delay), so when the slot contents change, `applySavedLags` looks for one method that covers
every chosen device, preferring mic, and applies `slowest − own`. Bluetooth lag can drift 10–30 ms
between connections, so these are a starting point; a sync refreshes them.

Both mute the captured program while they run, and a sync started while stopped runs in a temporary
session that ends with it. The app needs `NSMicrophoneUsageDescription` and the
`com.apple.security.device.audio-input` entitlement (hardened runtime) for mic sync only.

### Delay model

The engine keeps a shared base latency (45 ms) and raises it 10 ms at a time on underruns. The user's
delay is added on top as each output's manual compensation. The base applies to both speakers equally,
so raising it never changes the alignment the user set. The interface shows only the user's delay.

### Volume model

Three levels multiply: kyber.'s slider (v² taper), the speaker's own macOS volume, and the speaker's
hardware. kyber. owns only the first. Because the second can't be reached with the volume keys unless the
speaker is the default output, kyber. raises it once on play when it's low and shows a warning if it's
lowered afterwards (FR-11).

## Data

```swift
struct KyberSettings: Codable {
    var schemaVersion = 2                       // 1 stored outputA/outputB; migrated on load
    var slots: [String?] = [nil, nil]           // device UID per slot, a first, 2...4 entries
    var channelMode: ChannelChoice = .stereo    // .stereo | .mono
    var devices: [String: DeviceMemory] = [:]   // remembered per UID
    var setups: [Setup] = []                    // named device combinations (FR-37)
}
struct DeviceMemory: Codable {
    var lastKnownName: String
    var volume: Double = 0.25                   // 0...1
    var muted = false
    var delayMs: Int = 0                        // 0...1000
    var lags: [String: Double] = [:]            // last measured lag per sync method, ms
    var nickname: String?                       // listener's name for it, shown instead (FR-38)
}
struct Setup: Codable, Identifiable {
    var id: UUID
    var name: String                            // unique, any case
    var slots: [String]                         // device UIDs, a first, 2...4, all chosen
    var channelMode: ChannelChoice
    var devices: [String: SetupDevice]          // name, volume, muted, delayMs as saved
}
```

A setup keeps its own copy of each device's values, so forgetting a device or changing its levels later
doesn't change the setup; applying it writes its values back into `devices`. Applying a setup doesn't
use saved lags (FR-36): the setup's delays win. `setups` and `nickname` are optional in the JSON, so
settings saved before them load unchanged and the schema stays 2.

Mute all, test and sync state aren't saved. The log records start/stop with reason, sample rates, underruns,
disconnects, reconnects, macOS volume changes and errors.

## Build and packaging

- Swift Package Manager, Swift 5.10, macOS 14.4 SDK or newer. Full Xcode isn't required.
- Targets: `SyncForgeRT` (C), `SyncForgeCore`, `sfctl` (engine CLI), `KyberCore`, `Kyber` (app),
  `kyber-selftest`.
- `scripts/build-app.sh` builds release arm64, runs the self-test, assembles `build/kyber.app` with icon and
  fonts, writes `Info.plist` (`LSUIElement`, `NSAudioCaptureUsageDescription`, `NSMicrophoneUsageDescription`,
  minimum macOS 15.0) and signs with hardened runtime and the audio-input entitlement. No sandbox, no
  network entitlement.
