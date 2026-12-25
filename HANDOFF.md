# Handoff

Updated 24 December 2026.

## State

Version 2 follows `mocks/v2.html`, with the feature list in `mocks/v2-features.md`. Install it in Flarestore from `https://raw.githubusercontent.com/aguoguoguo/gr-transfer/gh-pages/source.json`. App changes go through a pull request, which tests them. A push to `main` only builds and releases, without testing.

On 24 December Austin used version 1 with a real GR III: **connecting automatically works, and transferring photos works.** Version 2 has only met a pretend camera so far. Bluetooth, Wi-Fi joining and the download order are the same code as in version 1.

Next: live view and remote shutter, as a separate update. Austin approved the idea, and it needs trying on the real camera early.

## How connecting works

1. **Connect** finds the camera over Bluetooth, wakes it, reads its Wi-Fi name and password, turns its Wi-Fi on, and asks iOS to join.
2. **Join the Wi-Fi myself** needs neither Bluetooth nor the Wi-Fi joining permission.
3. During both, the app asks `http://192.168.0.1/v1/props` every couple of seconds and moves on as soon as a Ricoh answers.
4. New in version 2: once a camera is paired, opening the app does step 1 by itself, quietly. A setting turns that off.

## How the camera is shared

The camera answers one request at a time. `PhotoLoader` asks in order of use: the open photo, what's on screen, then dates and small pictures of everything else. A transfer pauses it completely, so browsing then shows only what's already on the iPhone. Photos picked during a transfer go next.

## What's kept on the iPhone

In Application Support:

- `transferred.jsonl`: every photo that's in Photos. Version 1's lines have no size, so those show "Transferred" without one.
- `library.json`: favourites, skipped, waiting, failed and history.
- `catalog/`: the last photo list, details and small pictures (all 160 px ones, the last 400 at 720 px). Not in backups. If a folder's newest known photo turns out to be another picture, everything known about that folder is dropped: it's another card.

## Not confirmed on real hardware

- Photo details: dates, shutter, aperture, ISO, exposure and "shots left". The field names come from others' notes.
- How long dates take on a full card, and whether the camera minds being asked for pictures for minutes on end.
- Waking a camera that is switched off.
- Full size, large batches, and carrying on after a dropout.
- Joining the Wi-Fi by hand.
- Whether portrait photos come out the right way up. The small pictures are said to be unrotated, so the app turns them using `/info`.
- Transfer speed, and whether iOS keeps the connection when the app leaves the screen.

## What others found on real cameras

Read in other projects, not checked by us. Sources are in the README.

- GR III: single-threaded web server, so the app sends one request at a time. Turning Wi-Fi on over Bluetooth is refused (0x80) until operation mode is 0, 1 or 3. A waking camera drops the Bluetooth link after about 5 seconds.
- GR III: pairing only works while the camera shows Execute Pairing. Asking at other times removes the phone from its list.
- GR IV: file lists come in pages of 3000. Errors can arrive as JSON under HTTP 200. No resuming half a file.
- Thumbnails are 160 × 120 with black bars. The app cuts them off.

## Choices worth knowing

- The size next to Transfer shows only for Full, from the camera's own numbers. The camera doesn't say how big an XS copy will be.
- "Transferred" goes by folder, file name and capture time. Deleting the app forgets it. Deleting a photo from Photos doesn't make it new again, but it can still be selected.
- Different from the mock: the sort menu is the iPhone's own, "Browse without the camera" only shows when there's something to browse, connecting by itself shows in the Photos banner, waiting photos have a "Transfer" banner once the camera is connected, and waiting photos can be removed.

## Checking

Runs take about 10 minutes, so check everything possible on the Mac first, collect every failure from a run, and push one combined fix.

- **Pull request:** five Macs at once, GitHub's limit. The `build` job builds the app and its tests, checks the fake camera and makes the iPhone build. The other four start their simulators meanwhile, pick up that build and share the unit tests, the large batch and four walkthroughs. The fifth walkthrough, a short one, gets a Mac when `build` is done. All of them finish even if one fails, and a newer push stops the older run.
- **Push to `main`:** builds and releases. Changes to only Markdown, `mocks/` or `docs/` start nothing.
- **By hand** (Actions, Run workflow): the unit tests, one walkthrough, or a release from `main`. `Tools/seed_walkthrough.sh` sets up what each walkthrough needs, so they don't depend on each other.

What makes a run slow is starting a simulator: about four minutes on each Mac before the first test, however few tests it has. `Tools/start-simulator.sh` turns off things the app doesn't use to keep that down. Saving a started simulator for the next run was tried and doesn't help. More Macs would, but GitHub gives a free account five at a time.

The workflow puts `Tools/fake_camera.py` at the real camera's address on the build machine and walks through the whole app. The `screenshots` artifacts of each run have every screen in light and dark, the app's log and the fake camera's log.
