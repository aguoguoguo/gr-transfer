# GR Transfer

An iPhone app that copies JPEGs from a Ricoh GR III to Photos over the camera's own Wi-Fi. Pick many at once, choose XS (1920 × 1280) or full size, transfer. iOS 17 or later.

- New photos come first. Photos you've already transferred sit below them, marked.
- Tap to select, drag sideways to select several, hold to see one large.
- Saves to an album called GR.
- If the connection drops, what was saved stays saved and the rest can carry on.
- Never deletes or changes anything on the camera.

**Install:** add `https://raw.githubusercontent.com/aguoguoguo/gr-transfer/gh-pages/source.json` to Flarestore or AltStore.

## Working on it

GitHub Actions tests and builds every push to `main` and publishes a release. `HANDOFF.md` has the current state and `AGENTS.md` the rules. The approved design is `mocks/v1.html`, number 1. Edit `mocks/v1.src.html`, then run `node mocks/build.mjs`.

Try the camera side without a camera: `python3 Tools/fake_camera.py`.

## Thanks

The camera's protocol was worked out by other people. This app contains none of their code:
[ricoh-wireless-protocol](https://github.com/CursedHardware/ricoh-wireless-protocol),
[ricoh-gr-bluetooth-api](https://github.com/dm-zharov/ricoh-gr-bluetooth-api),
[gr-photo](https://github.com/jeph/gr-photo),
[GReat Image Downloader](https://github.com/adriantache/GReat-Image-Downloader).

The sample photos in `mocks/img` and `mocks/img2` are from picsum.photos (Unsplash). Not made by or connected with Ricoh.
