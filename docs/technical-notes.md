# Technical notes

How the camera talks over USB and stores pictures. This was worked out from the camera itself and from the original Windows drivers. The working code is `core/chameleon_core.c` in the app.

## USB identity

| Mode | USB ID | Data endpoint |
|---|---|---|
| Photo | 0851:1544 | 0x84, bulk |
| Webcam | 0851:1543 | 0x84, isochronous, alternate settings 1 to 4 (256, 504, 768, 1008 bytes) |

The connection is USB 1.1 (12 Mb/s). Vendor 0851 is Macronix, which made the main chip.

## Commands

All are vendor control requests that read from the device (request type 0xC0). For most of them, a first reply byte of 1 means "busy, ask again".

| Mode | Request | Value, index | Meaning |
|---|---|---|---|
| Photo | 0x00 | 0, 0 | Number of pictures (2 bytes, low byte first) |
| Photo | 0x01 | picture, 1 | Picture size, in reply bytes 1 to 3 (low byte first) |
| Photo | 0x02 | picture, 0 | Prepare a picture, then read it from the endpoint |
| Photo | 0x04 | 1, 0 | Take a picture. Reply 0 = taken, 2 then 1 = memory full |
| Webcam | 0x15 | 0, 0 | Status |
| Webcam | 0x13 | 1, 0 | Video on |
| Webcam | 0x10 | 0, 0 | Stream setting, exact meaning unknown |
| Webcam | 0x12 | 0, 0 | Setting, exact meaning unknown |
| Webcam | 0x0F | width, height | Resolution |

Pictures are numbered from 0 in these commands. The webcam start order is 0x15, 0x13, 0x10, 0x12, alternate setting 4, 0x0F.

**No delete or format command is known.** Do not try unknown command numbers without a backup of the pictures: one of them could erase the camera.

## Picture format (.raw files)

It is a private format similar to JPEG: 8 x 8 blocks, with colour at half resolution.

- **Header, 6 bytes**, for example `00 04 a8 83 e0 00`.
  - Byte 1 was 4, 5 or 6 in the saved photos and follows how bright the scene was. Its exact meaning is unknown.
  - Width = (byte 2 & 0x3F) x 16. Height = (byte 3 & 0x7F) x 128 + (byte 4 & 0x7F).
- **Picture data**, starting with `40 80`: one group for each 16 x 16 area (1200 groups at 640 x 480). Each group has a 2-byte marker, then four brightness blocks and two colour blocks.
- Pictures are stored **mirrored left to right**, so the decoder flips them.
- The brightness and colour tables are estimates fitted to 38 real photos, not values from LARGAN.
- Webcam frames use the same format. A frame begins at the start of a USB packet.

The full bit layout is in the comment at the top of `core/chameleon_core.c`.

### Extra bytes before the first picture

One download of a picture arrived with 4 extra bytes in front (`51 41 47 01`, "QAG" and 1). A second download of the same picture did not have them, and was otherwise identical. The app therefore searches for the header instead of expecting it at byte 0.

## The original Windows software

- **Boser SmartCam** (files dated 2000 to 2001): the same camera under another brand. It gave us the USB commands and the first window layouts.
- **LARGAN Chameleon v5.16** (October 2001): made of `dsc.exe` (photos), `video.exe` (webcam), `CMonitor.exe` (asks to open the program when the camera is plugged in), `KC.exe` (language choice) and `DelCham.exe` (uninstaller). The app's Classic look and the wording of its 9 languages come from here.
- **ArcSoft Camera Suite CD (2000)**: PhotoImpression and VideoImpression for Windows. If you own the CD, `tools/make_templates.py` can convert the frames, cards and fantasy scenes in its `CONTENTS` folder for the app. They are not included here.

None of this Windows software runs on a Mac.
