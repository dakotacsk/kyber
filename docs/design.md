# kyber. system design

kyber. is a SwiftUI menu-bar app on top of the MIT-licensed [SyncForge](https://github.com/alexandrustefan/syncforge)
engine, vendored in `Vendor/SyncForgeKit`. The engine's C real-time layer and Swift device layer are kept
almost as they are. kyber. adds a controller that enforces two outputs, its own settings store and log,
and the interface. Requirement IDs refer to [requirements.md](requirements.md).

## Architecture

```mermaid
flowchart LR
  subgraph UI["Sources/Kyber · SwiftUI, main thread"]
    MB[MenuBarContent]
    MW[MainWindowView]
    SA[ChannelStripView a]
    SB[ChannelStripView b]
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
    RA[OutputRenderer a]
    RB[OutputRenderer b]
  end
  UI --> KC
  KC --> SS & DL & PP & DV & AD
  AD --> SE
  SE --> DM & CAP & RA & RB
  CAP --> RING --> RA & RB
```

### Signal path

```
system playback → process tap (excludes kyber.) → source ring → renderer a / b → speaker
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
| Renderer IOProc ×2 | One per speaker, C only | Reads parameter snapshots, never waits |

## Components

| Component | File | Responsibility |
|---|---|---|
| `KyberController` | `KyberCore/KyberController.swift` | Owns `RoutingState`. Enforces two distinct outputs. Maps settings to engine profiles. Runs start/stop, test, recovery, the sleep observer and the 1 Hz tick (test countdown, permission heuristic, underrun logging, macOS volume check). |
| `EngineDriving` / `SyncForgeEngineAdapter` | `KyberCore/EngineDriving.swift` | The only code that touches `SyncEngine`. In-memory profile store, manual delay mode, flat EQ, 1 s max delay, 2 s reconnect fade. Filters private, virtual and aggregate devices out of the list. A fake engine implements the same protocol for tests. |
| `SettingsStore` | `KyberCore/SettingsStore.swift` | JSON `KyberSettings` in UserDefaults (`kyber.settings`), saved 0.5 s after the last change. Values are clamped on load. |
| `SystemProcessProbe` | `KyberCore/ProcessProbe.swift` | Resolves kyber.'s own Core Audio process object (FR-9) and reports whether another process is playing (FR-24). |
| `SystemDeviceVolume` | `KyberCore/DeviceVolume.swift` | Reads and sets each output's macOS volume and mute (FR-11). |
| `DiagnosticsLog` | `KyberCore/DiagnosticsLog.swift` | `os.Logger` plus `~/Library/Logs/kyber/kyber.log`, rotated at 512 KB with one backup. Events only, never audio. |
| `SystemAudioCapture` | SyncForge, changed | Global stereo tap excluding kyber., `muteBehavior = .mutedWhenTapped`, private aggregate device. Throws if kyber.'s process object can't be resolved. |
| `SourceRing`, `OutputRenderer` | SyncForge | Shared timeline ring; per-device IOProc with delay read, resampler, drift servo, gain, fade, limiter. |

Local changes to the engine are listed in [`Vendor/SyncForgeKit/UPSTREAM.md`](../Vendor/SyncForgeKit/UPSTREAM.md).
SyncForge's calibration, microphone, Live Sync and AutoEQ code is still compiled but never called.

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
    var schemaVersion = 1
    var outputA: String?                        // device UID
    var outputB: String?
    var channelMode: ChannelChoice = .stereo    // .stereo | .mono
    var devices: [String: DeviceMemory] = [:]   // remembered per UID
}
struct DeviceMemory: Codable {
    var lastKnownName: String
    var volume: Double = 0.25                   // 0...1
    var muted = false
    var delayMs: Int = 0                        // 0...1000
}
```

Mute all and test state aren't saved. The log records start/stop with reason, sample rates, underruns,
disconnects, reconnects, macOS volume changes and errors.

## Build and packaging

- Swift Package Manager, Swift 5.10, macOS 14.4 SDK or newer. Full Xcode isn't required.
- Targets: `SyncForgeRT` (C), `SyncForgeCore`, `sfctl` (engine CLI), `KyberCore`, `Kyber` (app),
  `kyber-selftest`.
- `scripts/build-app.sh` builds release arm64, runs the self-test, assembles `build/kyber.app` with icon and
  fonts, writes `Info.plist` (`LSUIElement`, `NSAudioCaptureUsageDescription`, minimum macOS 15.0) and signs
  with hardened runtime. No sandbox, no microphone usage string, no network entitlement.
