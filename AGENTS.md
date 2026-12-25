# GR Transfer

iPhone app (SwiftUI, iOS 17+, Swift 5 mode) that copies JPEGs from a Ricoh GR III to Photos over the camera's Wi-Fi. Start with `HANDOFF.md` for the current state.

## Rules

- This repo is public. No personal details, keys, Wi-Fi passwords, serial numbers or anyone's own photos.
- Never delete or change photos on the camera. The only write the app sends is `POST /device/finish` (turn off).
- JPEG only. No RAW, video, editing, filters or location tagging. Live view and remote shutter are for a later update.
- Never start a transfer without a tap.
- One request to the camera at a time. The GR III's web server is reported to be single-threaded.
- During a transfer the camera gets no other requests at all. `PhotoLoader.pause` sees to it, and a test checks it.
- `transferred.jsonl` is the record of what's already transferred. Lines from version 1 have only `id` and `taken` and must keep working. Only add optional fields.
- Never log a password or serial number. Use `log("...")` from `Core/AppLog.swift`.
- The design is `mocks/v2.html`, light and dark. Keep its wording and colours (`Views/Theme.swift`).
- Don't copy code from other camera projects. Many are AGPL, GPL, non-commercial or have no licence.
- No third-party packages.

## Layout

| Path | What |
|---|---|
| `GRTransfer/Core` | Foundation only: models, HTTP client, transfer loop, log. `TransferLedger`: what is in Photos. `Library`: favourites, skipped, waiting, history. `Catalog`: list, details and small pictures for when the camera is off |
| `GRTransfer/Camera` | Bluetooth, joining Wi-Fi, loading grid images, saving to Photos |
| `GRTransfer/Views` | Screens. `AppModel.swift` holds the state |
| `Tools/fake_camera.py` | Pretend camera for tests, standard-library Python |
| `Tools/build-tests.sh`, `fetch-tests.sh`, `start-simulator.sh`, `run-tests.sh` | What GitHub's Macs do in a test run |
| `project.yml` | XcodeGen makes the Xcode project from it |

## Checking

There is no Xcode on Austin's Mac. `Tools/typecheck.sh` type-checks the whole app here in seconds. GitHub Actions builds, tests and photographs every screen. A pull request does all that without releasing. A push to `main` releases without testing, so never push app changes straight to it. A run takes about 10 minutes: check what you can here first, and fix all of a run's failures in one push.
