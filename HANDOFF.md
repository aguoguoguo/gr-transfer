# Handoff

Updated 24 December 2026.

## State

First version, published. Install it in Flarestore from `https://raw.githubusercontent.com/aguoguoguo/gr-transfer/gh-pages/source.json`. Every push to `main` that passes makes a new release, so put `[skip ci]` in the message for mocks and notes.

Tested against a pretend camera in the iPhone simulator on GitHub: every screen, a dropout, and 240 XS plus 30 full-size photos in one go. On 24 December Austin installed it and used it with a real GR III: **connecting automatically works, and transferring photos works.** No more detail than that.

Next: `mocks/v2.html` proposes a fuller app, with the feature list in `mocks/v2-features.md`. **Waiting for Austin to approve it. Don't build it before that.**

## How connecting works

1. **Connect** finds the camera over Bluetooth, wakes it, reads its Wi-Fi name and password, turns its Wi-Fi on, and asks iOS to join.
2. **Join the Wi-Fi myself** needs neither Bluetooth nor the Wi-Fi joining permission.
3. During both, the app asks `http://192.168.0.1/v1/props` every couple of seconds and moves on as soon as a Ricoh answers.

## Not confirmed on real hardware

- Waking a camera that is switched off.
- Full size, large batches, and carrying on after a dropout.
- Joining the Wi-Fi by hand.
- Whether portrait photos come out the right way up in the grid. The small pictures are said to be unrotated, so the app turns them using `/info`.
- Transfer speed, and whether iOS keeps the connection when the app leaves the screen.

## What others found on real cameras

Read in other projects, not checked by us. Sources are in the README.

- GR III: single-threaded web server, so the app sends one request at a time. Turning Wi-Fi on over Bluetooth is refused (0x80) until operation mode is 0, 1 or 3. A waking camera drops the Bluetooth link after about 5 seconds.
- GR III: pairing only works while the camera shows Execute Pairing. Asking at other times removes the phone from its list.
- GR IV: file lists come in pages of 3000. Errors can arrive as JSON under HTTP 200. No resuming half a file.
- Thumbnails are 160 × 120 with black bars. The app cuts them off.

## Choices worth knowing

- The size next to Transfer shows only for Full, from the camera's own numbers. The camera doesn't say how big an XS copy will be.
- "Already transferred" goes by folder, file name and capture time, in a file on the phone. Deleting the app forgets it. Deleting a photo from Photos doesn't make it new again, but it can still be selected.
- Additions to the mock: the connection log button, "Back to photos" on Done, first-time pairing instructions, the join-by-hand steps, and messages when something fails.

## Checking

The workflow puts `Tools/fake_camera.py` at the real camera's address on the build machine and walks through the whole app. The `screenshots` artifact of each run has every screen, the app's log and the fake camera's log.
