# LARGAN Chameleon for Mac

An unofficial Mac app for the original **LARGAN Chameleon** "3-in-1" digital camera (about 2000 to 2001), also sold as the **Boser SmartCam**. LARGAN's own software was for Windows. This app copies photos off the camera and shows its webcam video on a current Mac, without a separate driver.

It was written by studying the camera and its Windows drivers. It is not made or endorsed by LARGAN, Boser or ArcSoft.

## Is this your camera?

Connect the camera, then open **System Information > USB** on your Mac and look for vendor ID `0x0851`:

| Product ID | Camera when plugged in | What the app opens |
|---|---|---|
| `0x1544` | Switched **on** | Photos |
| `0x1543` | Switched **off** (its screen shows "PC") | Live video |

To change mode, unplug the camera, switch it on or off, and plug it in again. Other LARGAN models, such as the Chameleon Mega, use different software and are not supported.

## What it does

- Downloads the photos (up to 640 x 480) and saves new ones automatically in `Pictures/LARGAN Chameleon`, skipping any it has saved before
- Develops them in a choice of looks: Natural, Vivid, Warm Film, Black & White, or Untouched 2001. An uncorrected PNG and the camera's raw data are kept next to every saved photo.
- Takes a picture by remote control
- Shows live webcam video, takes snapshots and records MP4 without sound
- Makes greeting cards, invitations and calendars
- Offers two appearances: one modelled on the original Windows program, and a Mac one

The app never deletes pictures from the camera. It has no delete or format command.

## What has been tested

This is a hobby project, tested with one camera.

| | Status |
|---|---|
| First version (October 2026) | Downloaded photos and showed webcam video from a real camera |
| Version 2.6 (December 2026) | Built on an Apple silicon Mac. Downloaded and automatically saved 15 photos from a real camera |
| Current version, 2.7 (December 2026) | Not yet used with a camera. Only the C code for the photo looks has changed since 2.6 |
| Webcam mode | Worked in October. Not confirmed with the December versions |
| Retrying damaged pictures | Tested only with a simulated camera |
| Picture decoder and download code | Tested against a simulated camera, using raw data from a real one |
| This public copy | Has its own icons and leaves out some artwork (see below) |
| Intel Macs | Should build, not tested |

**Back up your pictures before you rely on it.** If you try it, please open an issue and say what worked, with your Mac model and macOS version.

## Install

There is no ready-made download. You build the app yourself, which takes about a minute. It needs macOS 12 or later.

1. On this page, choose **Code > Download ZIP** and open the ZIP file.
2. Open **Terminal**, type `bash ` with a space after it, drag the file `build.sh` into the window and press Return.
3. If it asks for Apple's Command Line Tools, click **Install**, wait, then repeat step 2.
4. Finder shows **LARGAN Chameleon.app**. Drag it into Applications.

If the build stops, the reason is in `build/build.log`.

## Connect the camera

The camera has a USB-A socket, so it needs a USB-A to USB-A cable, plus a USB-C adapter on newer Macs. Photos take about half a second each to transfer, and video runs at about 9 frames per second at 320 x 240. That is the camera's own speed.

If a photo arrives damaged, the app tries again by itself. Details go to `~/Library/Logs/LARGAN Chameleon/`. Raw files in that folder are your pictures, so look before you attach them to an issue.

## For developers

| Path | Contents |
|---|---|
| `core/` | Picture decoder and USB protocol, in C |
| `app/` | The app, in Swift and AppKit |
| `tools/chameleon-cli.c` | Command-line tool, built as `build/chameleon-cli` |
| `test/download_test.c` | Download test with a simulated camera. It needs a `.raw` file from a camera. |
| `docs/technical-notes.md` | USB commands and picture format |
| `docs/camera-guide.md` | The camera's buttons, modes and specifications |

Please don't send the camera unknown commands without a backup. One of them could erase it.

## What is not included

LARGAN's drivers, manual and logo, and the ArcSoft artwork, belong to their owners. The menu item **Frames, Cards & Fantasy** therefore has no pictures in it. If you own the ArcSoft Camera Suite CD that came with the camera, you can add them before building (needs Python with Pillow):

    python3 tools/make_templates.py "/path/to/CD/CONTENTS" templates

## License and credits

The app is under the [MIT license](LICENSE). It includes [libusb](https://libusb.info) 1.0.27, which is under the LGPL 2.1 or later ([license text](third_party/libusb/COPYING)). The complete source is here, so you can change libusb and build again.

The short button and menu texts in `app/Languages.swift` come from LARGAN's original program and are not covered by the MIT license. LARGAN, Chameleon and other names belong to their owners and are used only to say which camera this is for.

The app was written with the help of Claude, an AI model by Anthropic.
