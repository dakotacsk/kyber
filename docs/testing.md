# Testing kyber.

## Self-test

```bash
swift run -c release kyber-selftest
```

Runs the controller against a fake engine, process probe and volume control. Covers the two-output rule,
volume taper, delay clamping and rate limiting, mute, mono, test sound, disconnect and reconnect, sleep,
permission detection, saved settings, the macOS volume raise, 2–4 slots and settings migration, tap
and mic sync driven step by step with a fake clock, saved lags, and setups and device profiles (save,
apply, rename, forget, and loading settings saved before them). `scripts/build-app.sh` runs it on every build.

XCTest needs full Xcode, so the upstream engine tests in `Vendor/SyncForgeKit/Tests` only run there.

## Hardware baseline

Before trusting the app with two speakers, check the stock engine plays both together:

```bash
swift run -c release sfctl devices
swift run -c release sfctl run --out <UID_A> --out <UID_B> --seconds 60
```

## Failure matrix

Run each with two speakers playing music. Record pass or fail and what the log says.

| Case | Expected |
|---|---|
| Deny System Audio Recording on first play | Permission banner with "open settings". |
| Revoke the permission while playing | Stops within 3 s, permission banner. |
| Pick the same speaker for a and b | Not selectable. |
| Turn speaker a off, then on | b keeps playing; a fades in, "check timing". |
| Same for speaker b | Mirror of the above. |
| Turn both off | Stops, normal playback returns, selections kept. |
| Sleep and wake | Stopped after wake, nothing plays until play. |
| Speaker at 8% in macOS, then play | Raised to 50%, audible. |
| Lower a speaker in Audio MIDI Setup while playing | Not undone; strip shows "speaker at N%". |
| Tap sync with two speakers, then check with **test** | Clicks land together. |
| Tap sync with a hearing aid and a speaker | Speech lines up; no echo between them. |
| Tap sync, don't tap on one device | "only N of 8 taps", delays unchanged. |
| Mic sync with two speakers | Delays set, "synced · mic" on each strip. |
| Mic sync with earbuds chosen | "mic couldn't hear …", delays unchanged. |
| Deny the microphone on first mic sync | "mic: …denied", delays unchanged. |
| Add c and d, play, remove b | All play; c moves up to b without a gap on the others. |
| Stop | Audio back on the default output within 1 s. |
| Quit from the menu bar | Same as stop. |
| `kill -9` while playing | Normal playback returns. |
| Save two setups, switch between them while playing | Strips, levels and delays follow; audio keeps playing on devices in both. |
| Apply a setup whose speaker is off | That slot shows off; the others play. |
| Rename a device, then open its picker and a setup | The nickname shows everywhere. |

## Soak

30 minutes, music then browser speech, window closed:

```bash
pid=$(pgrep -x Kyber); while sleep 10; do ps -o %cpu=,rss= -p $pid; done > soak.csv
```

Pass: average CPU ≤ 15%, RSS < 200 MB, no crash, feedback, stuck-silent speaker or repeated underruns in
`~/Library/Logs/kyber/kyber.log`. Note any audible drift separately.

## Compatibility report

Speaker models, macOS build, sample rates, Wi-Fi band (2.4 or 5 GHz) and limitations. Cochlear implant
support stays marked unverified.
