# GR Transfer

iPhone app (SwiftUI, iOS 17+, Swift 5 mode) that copies JPEGs from a Ricoh GR III to Photos over the camera's Wi-Fi. Start with `HANDOFF.md` for the current state.

## Rules

- This repo is public. No personal details, keys, Wi-Fi passwords, serial numbers or anyone's own photos.
- Never delete or change photos on the camera. The only write the app sends is `POST /device/finish` (turn off).
- JPEG only. No RAW, video, live view, remote shutter, editing or location tagging.
- One request to the camera at a time. The GR III's web server is reported to be single-threaded.
- Never log a password or serial number. Use `log("...")` from `Core/AppLog.swift`.
- The design is `mocks/v1.html`, design 1 (Camera roll). Keep its wording and colours. Light mode only.
- Don't copy code from other camera projects. Many are AGPL, GPL, non-commercial or have no licence.
- No third-party packages.

## Layout

| Path | What |
|---|---|
| `GRTransfer/Core` | Foundation only: models, HTTP client, saved-photo ledger, transfer loop, log |
| `GRTransfer/Camera` | Bluetooth, joining Wi-Fi, loading grid images, saving to Photos |
| `GRTransfer/Views` | Screens. `AppModel.swift` holds the state |
| `Tools/fake_camera.py` | Pretend camera for tests, standard-library Python |
| `project.yml` | XcodeGen makes the Xcode project from it |

## Checking

There is no Xcode on Austin's Mac, so GitHub Actions builds and tests. Locally you can only type-check files that don't need UIKit: `swiftc -typecheck GRTransfer/Core/*.swift`.
