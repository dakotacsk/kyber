# kyber.

A menu-bar Mac app that plays your system audio on two to four Bluetooth devices at once, with separate
volume, mute and delay for each, and a sync that sets the delays by microphone (speakers) or by tapping
(hearing aids and anything else). Named setups switch between device combinations, and a devices window
manages every speaker kyber. remembers. Built on the [SyncForge](https://github.com/alexandrustefan/syncforge)
audio engine (MIT), vendored in `Vendor/SyncForgeKit`.

## Docs

| Doc | What |
|---|---|
| [Requirements](docs/requirements.md) | Goals, user stories, functional and non-functional requirements, interface |
| [Design](docs/design.md) | Architecture, components, states, recovery, data, build |
| [Testing](docs/testing.md) | Self-test, hardware baseline, failure matrix, soak |
| [Troubleshooting](docs/troubleshooting.md) | Quiet speaker, permission, echo, dropouts |

The approved screens are on the [interface canvas](https://claude.ai/artifact/NAKvkiQnVnmrSFrPiimpjZ).

## Build

Needs Apple Silicon and Command Line Tools (Swift 5.10, macOS 14.4 SDK or newer). Full Xcode is not required.

```bash
scripts/build-app.sh
open build/kyber.app
```

`build-app.sh` compiles in release mode, runs the self-test, bundles `build/kyber.app` with its icon and fonts,
and signs it. Set `KYBER_SIGN_IDENTITY` to an Apple Development identity so macOS keeps the System Audio
Recording permission across rebuilds (ad-hoc builds get asked again after each rebuild). `KYBER_BUNDLE_ID`
overrides the placeholder bundle ID `app.kyber.kyber`.

## Test

```bash
swift run -c release kyber-selftest      # app logic: 36 tests, no XCTest needed
```

The upstream engine tests in `Vendor/SyncForgeKit/Tests` use XCTest, which only ships with full Xcode.

Hardware tests (engine baseline, failure matrix, soak) are in [docs/testing.md](docs/testing.md).

## Layout

| Path | What |
|---|---|
| `Sources/KyberCore` | App logic without UI: settings, `KyberController` state machine, engine adapter, process probe, macOS volume, log |
| `Sources/Kyber` | SwiftUI app: menu bar, main window, channel strips, brand tokens |
| `Sources/kyber-selftest` | Assertion tests run against a fake engine |
| `Vendor/SyncForgeKit` | Pinned SyncForge engine; local changes in `UPSTREAM.md` |
| `Resources` | Logo and bundled fonts (Bricolage Grotesque, Figtree; SIL OFL) |
| `scripts/build-app.sh` | Build, test, bundle and sign |

## Files on disk

- Settings: `defaults read app.kyber.kyber kyber.settings`
- Log: `~/Library/Logs/kyber/kyber.log` (512 KB, one backup) and `engine.log`
- No audio is ever written.

## Debug

`KYBER_SNAPSHOT=/tmp/kyber.png build/kyber.app/Contents/MacOS/Kyber` writes a PNG of the window after 3 s.
Add `KYBER_SNAPSHOT_WINDOW=devices` to capture the devices window instead.
