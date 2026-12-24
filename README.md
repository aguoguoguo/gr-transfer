# GR Transfer

An iPhone app that copies JPEGs from a Ricoh GR III to Photos over the camera's own Wi-Fi. Pick many at once, choose XS (1920 × 1280) or full size, transfer. iOS 17 or later.

- Everything on the camera, by day: all, not transferred, or transferred.
- Tap a photo to open it, swipe, zoom, see its shutter, aperture and ISO.
- Hold one, or tap Select, to pick many. Take XS now and the full size later.
- Mark favourites, skip the ones you don't want, share.
- Keep browsing while it transfers. With the camera off, look through small copies and pick what to transfer next time.
- Saves to an album called GR, or another name. If the connection drops, the rest can carry on or wait.
- Light and dark.
- Never deletes or changes anything on the camera.

**Install:** add `https://raw.githubusercontent.com/aguoguoguo/gr-transfer/gh-pages/source.json` to Flarestore or AltStore.

## Working on it

GitHub Actions tests every pull request, and builds and publishes a release when it's merged to `main`. `HANDOFF.md` has the current state and `AGENTS.md` the rules. The approved design is `mocks/v2.html`. Edit `mocks/v2.src.html`, then run `node mocks/build-v2.mjs`. `Tools/typecheck.sh` checks the Swift code on a Mac without Xcode.

Try the camera side without a camera: `python3 Tools/fake_camera.py`.

## Thanks

The camera's protocol was worked out by other people. This app contains none of their code:
[ricoh-wireless-protocol](https://github.com/CursedHardware/ricoh-wireless-protocol),
[ricoh-gr-bluetooth-api](https://github.com/dm-zharov/ricoh-gr-bluetooth-api),
[gr-photo](https://github.com/jeph/gr-photo),
[GReat Image Downloader](https://github.com/adriantache/GReat-Image-Downloader).

The sample photos in `mocks/img` and `mocks/img2` are from picsum.photos (Unsplash). Not made by or connected with Ricoh.
