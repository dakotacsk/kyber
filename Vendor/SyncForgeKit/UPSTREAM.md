# Vendored SyncForge

- Upstream: https://github.com/alexandrustefan/syncforge (MIT, © 2026 Alexandru Stefan; see `LICENSE`)
- Pinned commit: `a1a2f4645b38133d0899560ef943a46555e917d0` ("Clarify speaker controls and calibration setup")
- Imported: `SyncForgeKit/Sources` and `SyncForgeKit/Tests`, unmodified except for the changes below.

## Local changes

| File | Change | Why |
|---|---|---|
| `SyncForgeCore/Engine/Permissions.swift` | Removed the `dlopen` of the private TCC framework; `SystemAudioPermission.status()` always returns `.unknown`. | Spec: no private permission calls. kyber. detects a blocked tap from silent capture (FR-24). |
| `SyncForgeCore/HAL/SystemAudioCapture.swift` | `prepareTap()` throws if kyber.'s own process object can't be resolved, instead of tapping without exclusion. Tap, aggregate and UID prefix renamed to kyber. | FR-9: never risk feedback. |
| `SyncForgeCore/Engine/SyncEngine.swift` | `startSyncClicks` multiplies the click gain by each output's program gain. Engine log moved to `~/Library/Logs/kyber/engine.log`. | FR-17: test clicks respect volume and mute. |
| `SyncForgeCore/Profiles/ProfileStore.swift` | Default file path under `Application Support/kyber`. | kyber. passes an in-memory store, so this file is never written. |

## Used, unused

kyber.'s mic sync uses `CalibrationEngine` and the microphone recorder (`sf_mic.c`) unchanged, with
`apply`, `autoEQ`, `verify` and level matching off. Live Sync and AutoEQ are compiled but never called.

## Updating

Re-copy `Sources`/`Tests` from a newer upstream commit, re-apply the table above, update the pinned commit,
then run `swift run kyber-selftest` and (with Xcode) the upstream XCTest suite.
