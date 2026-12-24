# GR Transfer version 2: features

Goes with `v2.html`. Austin approved it on 24 December 2026. Everything under "In version 2" is built. No automatic transfer, and JPEG only: Austin's decisions.

"Untested" means other people's notes on the GR III say it works, but we haven't tried it on a real camera.

## Since version 1

- Connect over Bluetooth, or join the Wi-Fi by hand
- Select all new, tap, or drag to select. XS or Full
- Progress, stop, carry on after a dropout, Done screen
- Saves to the GR album and marks what's transferred
- Battery level, turn off camera, connection log

## In version 2

- **Tap opens a photo:** swipe, pinch to zoom, tap to hide everything else. It opens with the camera's 720 px copy, then loads XS so zooming is sharp. True 100% needs the Full file.
- **Select many:** the Select button, or hold a photo. Then tap, drag, pick a day, or take everything not transferred.
- **All, Not transferred, Transferred**, grouped by day, with sorting. The camera gives dates one photo at a time, so a big card fills in gradually the first time. Untested speed.
- **Photo info:** shutter, aperture, ISO, exposure, date, size. Untested.
- **Favourite:** becomes a Favourite in Photos after transfer.
- **Skip:** hides a photo from Not transferred. It stays on the camera, and can be undone.
- **XS now, Full later** for the same photo. Photos transferred before this version show "Transferred" without a size, because the app didn't record it.
- **Keep browsing while it transfers**
- **Transfers page:** waiting, saved, failed with Try again
- **Browse with the camera off:** small copies of photos already seen. Pick now, transfer at the next connection.
- **Share** a photo, transferred or not
- **Camera page:** battery, firmware, shots left (untested), settings
- **Settings:** usual size, album name, connect on open, turn off the camera when finished
- **Dark mode** and clearer empty and error screens

## Next update

- **Live view and remote shutter.** Ricoh's Image Sync app did this on the GR III, and the routes are in its firmware. Untested by us, and it needs its own build and a real-camera test first. This would be the first time the app makes the camera take pictures.

## Maybe later

- **Photos marked for transfer on the camera itself.** The camera has such a list. Untested.

## Left out, and why

- **RAW:** Austin's decision.
- **Transferring new photos by itself:** Austin's decision. Every transfer starts with a tap.
- **Transferring in the background:** iOS only lets an app join the camera's Wi-Fi while it's open, and pauses apps soon after they leave the screen.
- **Deleting from the camera:** never. The camera offers no way to do it anyway.
- **Opening one exact photo in Photos:** iOS only lets an app open Photos itself.
- **Recipes, looks, filters, editing:** Austin's decision.
- **Video:** not asked for.
- **Location tagging and maps:** the camera only has locations if an app feeds them to it all day.
- **Lock Screen progress and widgets:** they need a second signed part in the app, which may not survive Flarestore's signing.

## Where the camera facts come from

The protocol notes linked in the README. Live view, photo info and storage are described there for the GR III, mostly from reading its firmware and Ricoh's apps.
