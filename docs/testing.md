# Testing kyber.

## Self-test

```bash
swift run -c release kyber-selftest
```

Runs the controller against a fake engine, process probe and volume control. Covers the two-output rule,
volume taper, delay clamping and rate limiting, mute, mono, test sound, disconnect and reconnect, sleep,
permission detection, saved settings and the macOS volume raise. `scripts/build-app.sh` runs it on every build.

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
| Stop | Audio back on the default output within 1 s. |
| Quit from the menu bar | Same as stop. |
| `kill -9` while playing | Normal playback returns. |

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
