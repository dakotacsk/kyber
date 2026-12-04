# kyber. requirements

kyber. captures everything the Mac is playing and sends it to two, three or four Bluetooth devices at
the same time. Each device has its own volume, mute and delay. A sync measures every device's latency,
with the Mac's microphone for speakers or by tapping for hearing aids, and sets the delays.
The first release targets one M2 MacBook Pro (8 GB, macOS 26.5.2). Use with cochlear implant processors
is a later milestone.

## Goals

- Play the same audio from two to four outputs that macOS lists separately.
- Line their timing up automatically, including devices a microphone can't hear.
- Set volume, mute and delay on each speaker separately.
- Keep playing on one speaker when the other drops, and recover cleanly when it returns.
- Never leave the Mac silent or doubled after kyber. stops, crashes or the Mac sleeps.

**Not in this release:** continuous (live) sync, EQ, calls, per-app routing, accounts,
cloud features, launch at login, notarization and App Store distribution.

## Users

| Who | Situation | Needs |
|---|---|---|
| Listener (primary) | Two Bluetooth speakers paired to one Mac, wants to fill a room or two. | Start in one click, balance levels, fix an echo between speakers. |
| Tester | Checking new speakers, earbuds or hearing devices. | Pick any output, play a test click, read diagnostics. |
| Developer | Builds and maintains kyber. on SyncForge. | Clear module boundaries, reproducible build, logs that explain failures. |

The speakers must show up as two separate outputs in macOS. A manufacturer stereo pair that appears as
one output is one speaker to kyber.

## User stories

| ID | Story |
|---|---|
| US-1 | I pick speaker **a** and speaker **b** from my connected outputs. |
| US-2 | I press play once and hear the Mac's audio on both speakers, and not from the Mac itself. |
| US-3 | I turn one speaker down or mute it without touching the other. |
| US-4 | I delay the faster speaker until the echo disappears. |
| US-5 | I play a test click to hear the timing gap while I adjust delay. |
| US-6 | I switch to mono so both speakers play the full mix. |
| US-7 | I reopen kyber. and find my speakers, levels and delays as I left them. |
| US-8 | If one speaker drops, the other keeps playing and I'm told which one is lost. |
| US-9 | After my Mac sleeps, nothing plays until I press play again. |
| US-10 | If macOS blocks audio capture, kyber. tells me where to allow it. |
| US-11 | As a tester, I copy diagnostics to attach to a compatibility report. |

## Functional requirements

**must** ships in v1 · **should** ships unless it blocks release · **could** comes later.

### Outputs

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-30 | Two to four slots (a–d). "+ speaker" adds one; the × on a strip (shown with three or more) drops it and later slots move up a letter. | must | Three chosen devices all play; removing b turns c into b. |
| FR-1 | List every connected audio output with its connection state and sample rate. | must | Picker matches macOS Sound settings within 2 s of a change. |
| FR-2 | Assign one output to each slot. The same device can't be picked twice. | must | The device used by the other side shows its letter and can't be selected. |
| FR-3 | Show a remembered but disconnected device as "off" and keep the selection. | must | Turning a speaker off doesn't clear its slot. |
| FR-4 | Link to macOS Bluetooth settings. Pairing happens there. | should | "bluetooth" opens System Settings › Bluetooth. |

### Playback

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-5 | Play is enabled only when every slot holds a distinct, connected device. | must | With any slot empty, play is disabled. |
| FR-6 | Capture all system playback except kyber.'s own audio and send it to both outputs. | must | Music and browser audio reach both speakers, with no feedback. |
| FR-7 | Mute the Mac's normal output while routing, so audio isn't heard twice. | must | No sound from the default output while playing. |
| FR-8 | Stop releases capture and restores normal playback at once. | must | Audio returns to the default output within 1 s. |
| FR-9 | Abort start if kyber. can't exclude its own process from capture. | must | The error shows and no capture is created. |

### Per-speaker controls

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-10 | Volume 0–100% per speaker in 1% steps on a v² taper (25% ≈ −24 dB). New devices start at 25%. | must | Changing a's volume leaves b's level unchanged. |
| FR-11 | Leave each speaker's macOS volume alone, except: on play, a chosen speaker below 25% or muted in macOS is set to 50% and unmuted. Later changes are kept and flagged in its strip ("speaker at 8%", with **raise**). | must | A speaker at 8% in macOS is audible after play. Lowering it during playback isn't undone. |
| FR-12 | Mute per speaker, plus "mute all" in the menu bar. Mute fades and doesn't cut. | must | No click on mute or unmute. |
| FR-13 | Delay 0–1000 ms per speaker in 1 ms steps, by slider, − / + or typed digits. | must | Typing 120 sets 120 ms. Invalid input snaps back. |
| FR-14 | Delay and volume changes apply smoothly while playing. | must | Dragging the delay slider makes no clicks. |
| FR-15 | Stereo or mono for both speakers. Mono sends (L+R)/2 to both channels. | must | A left-only signal is heard on both channels in mono. |

FR-11 originally said kyber. never touches a speaker's macOS volume. It changed after the first test: a
speaker that isn't the Mac's default output can't be reached by the volume keys, so one left at 8% stayed
near silent at any kyber. setting. See [troubleshooting](troubleshooting.md#a-speaker-is-silent-or-very-quiet).

### Test sound

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-16 | Play a quiet click every 0.5 s on both speakers, replacing system audio while it runs. | must | The click offset changes as delay changes. |
| FR-17 | The click passes through each speaker's volume, mute and delay. | must | A muted speaker stays silent during the test. |
| FR-18 | The test stops after 30 s, on a second press, or on any interruption. | must | A countdown shows. Sleep or disconnect ends it. |

### Sync

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-31 | **Tap sync:** for each device in turn, play 8 clicks at random 1.3–2.6 s gaps; the listener taps (or presses space) on each. A tap counts 80 ms–1.5 s after the click leaves kyber. Each device's latency is the median tap lag minus the delay kyber. already applied. | must | Works for hearing aids and implant processors. |
| FR-32 | Tap sync fails a device with fewer than 5 counted taps or taps spread more than 60 ms (median absolute deviation), and then changes no delays. | must | "a: only 3 of 8 taps · try again". |
| FR-33 | **Mic sync:** the Mac's built-in microphone measures a chirp from each speaker (SyncForge calibration). If any device isn't heard, no delays change. | must | "mic couldn't hear b · try tap". |
| FR-34 | A sync sets delays so every device lines up with the slowest one (it gets 0 ms). Results over 1000 ms are clamped. | must | Latencies 150/280/40 ms give delays 130/0/240 ms. |
| FR-36 | **Saved lags:** a successful sync saves each device's lag, per method. When the devices in the slots change and every one has a saved lag from the same method (mic preferred), kyber. sets the delays from them and marks each strip "saved · tap" or "saved · mic". Otherwise delays stay as they are. "forget saved lag" in a device's picker clears it. | must | Sync AirPods with a speaker once; later picking them together sets the delays without a sync. |
| FR-35 | System audio is muted while a sync runs. A sync started while stopped ends stopped. A disconnect, sleep, stop or cancel ends it without changing delays. | must | Music doesn't play over the clicks. |

The tap result includes the listener's reaction time, but it's the same for every device, so it cancels
out of the differences. With 8 taps the error is typically 10–15 ms.

### Status and recovery

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-19 | Show state as stopped, playing, test, paused or no audio, with a colored lamp. | must | Window state matches the menu bar icon. |
| FR-20 | If a device disconnects, keep playing on the rest and mark the lost ones. | must | Audio continues with no gap over 200 ms. |
| FR-21 | When a lost speaker returns, fade it in over 2 s and show "check timing". | must | The notice stays until the user tests, edits delay or dismisses it. |
| FR-22 | If every device drops or capture fails, stop and release capture. Don't pick replacements. | must | Normal playback resumes and selections are kept. |
| FR-23 | On sleep, stop. After wake, keep selections and wait for play. | must | Nothing plays after wake until play is pressed. |
| FR-24 | Detect blocked System Audio Recording permission and show where to allow it. | must | "open settings" opens the right Privacy pane. |
| FR-25 | Mark delays "synced · tap" or "synced · mic" only while they're the values a sync set. | must | Editing any delay removes the mark. |

### Settings and diagnostics

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-26 | Save selected devices, channel mode and each device's volume, mute and delay automatically. | must | Settings survive quit and relaunch. |
| FR-27 | Always launch stopped. | must | No audio routes until play is pressed. |
| FR-28 | Keep a bounded local log and offer "copy diagnostics". | should | Log stays under 1 MB. The copy includes devices and recent events. |
| FR-29 | Link to the Mac's volume keys. | could | Deferred. Open question. |

### Setups and devices

| ID | Requirement | Priority | Acceptance |
|---|---|---|---|
| FR-37 | **Setups:** save the current devices (in slot order), channel mode and each device's volume, mute and delay under a name ("living room", "tv + hearing aids"). Applying one puts those devices back in the slots with those values, while stopped or playing. A device that's away shows as off. Saving under an existing name (any case) replaces that setup. Setups can be renamed, updated from the current state, reordered and deleted. Not during a sync. | should | Save two setups, switch between them from the header or the menu bar, and the strips match each time. |
| FR-38 | **Devices:** a devices window lists every remembered device (in a slot first, then connected, then by name) with its status, volume, delay, saved lags and the setups that use it. A device can get a nickname shown everywhere instead of its system name, have its saved lags cleared, or be forgotten when it isn't in a slot. | should | Rename a speaker "kitchen" and the strip, picker and setups say "kitchen". |

## Non-functional requirements

| ID | Area | Requirement | How we check |
|---|---|---|---|
| NFR-1 | CPU | Average ≤ 15% of one core while playing, window closed. | `ps -o %cpu` every 10 s during the soak. |
| NFR-2 | Memory | Resident memory < 200 MB. | `ps -o rss` during the soak. |
| NFR-3 | Stability | 30 min of music then speech with no crash, feedback, stuck-silent speaker or repeated underruns. | Soak test, log reviewed afterwards. |
| NFR-4 | Real-time safety | No allocation, locks, logging, syscalls or Swift in audio callbacks. | Review of the C render and capture paths. |
| NFR-5 | Sample rates | Mixed 44.1 and 48 kHz outputs play the same content. | Hardware test. |
| NFR-6 | Safety on failure | Killing the app restores normal playback. | `kill -9` while playing. |
| NFR-7 | Privacy | No audio stored. No network access. Settings and logs stay on the Mac. | Code review. No network entitlement. |
| NFR-8 | Accessibility | Every control has a VoiceOver label and works by keyboard. Text contrast ≥ 4.5:1. | VoiceOver pass. |
| NFR-9 | Platform | macOS 15 or later, arm64, qualified on 26.5.2. | Release build and hardware tests. |
| NFR-10 | Signing | Signed with a stable Apple Development identity so the permission grant survives rebuilds. | Rebuild, relaunch, no new prompt. |

## Interface

The approved screens are on the [interface canvas](https://claude.ai/artifact/NAKvkiQnVnmrSFrPiimpjZ).
The window is 480 pt wide, has no Dock icon and opens from the menu bar. Closing it keeps playback running.

| Screen | When it shows | Covers |
|---|---|---|
| Playing | Routing to both speakers. | FR-10–15, 19 |
| First run | No speakers chosen. | FR-1, 4, 5 |
| Choosing a speaker | Picker open on a or b. | FR-2, 3 |
| Test sound | Click running, with countdown. | FR-16–18 |
| One speaker lost | One output dropped. | FR-20 |
| Speaker reconnected | Lost output came back. | FR-21 |
| Permission needed | Capture blocked. | FR-24 |
| After sleep | Mac woke from sleep. | FR-23 |
| Menu bar | Always. | FR-12, 19, 28 |
| Sync | Tap or mic sync running. | FR-31–35 |
| Devices | "devices…" from the menu bar, the setups menu or a picker. | FR-37, 38 |

The header has a setups menu next to play. It shows the current setup's name ("· edited" once its
values change) or "setups", and lists every setup plus "save current…" and "devices…".

The window is 480 pt wide with two slots and widens by one strip (218 pt + 12 pt gap) per extra slot.
A sync covers the strips with a panel: a big tap pad in the device's color with progress dots, or a
spinner and status for mic sync.

Design rules: a is cobalt (#3F5BFF), b orange (#FF5A1F), c magenta (#D43D8C), d teal (#14897D) everywhere. Faders fill with halftone dots.
Labels are lowercase and one or two words. Lamps: green live, amber check, red lost, grey ready.
Type is Bricolage Grotesque (display) and Figtree (text) on cream (#FFF7EF).

## Open questions

- Which two speaker models are we qualifying?
- What bundle ID and Apple team should signing use?
- Should the Mac's volume keys scale both speakers (FR-29)?
- Is there a single-color glyph for the 16 pt menu bar icon?
