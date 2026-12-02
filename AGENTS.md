# Inkframe: agent notes

An offline iOS app (SwiftUI + Core NFC) that writes the person's own photos to
VidaBay Snap NFC e-ink frames. Unofficial; see the README's disclaimer.

## Hard rules

- No network calls, no analytics, no third-party SDKs. Photos stay on the
  device.
- The app sends only what it takes to show a picture. Never add a command that
  changes a frame's settings, key, lock ID, registration or firmware.
- Never commit vendor binaries, vendor documents or decompiled vendor code.
  Protocol notes go in `docs/protocol.md`, in our own words. Third-party
  open-source code may be used with its license and attribution kept.
- No real frame identifiers (UIDs, lock IDs, serials) or device reports in the
  repo: test fixtures use made-up values.
- One-line Conventional Commits, no em dashes.

## Protocol

See `docs/protocol.md`. Summary: an ISO-DEP tag, reached with Core NFC's
`NFCTagReaderSession(.iso14443)` and the NDEF application ID `D2760000850101`
in Info.plist. Every command is `00 4A 00 00`, a length and a body. A write
opens with the status query, the info read (firmware, screen size, session
value) and the lock ID read; writes to any firmware with a 400 x 400 screen
(tested on `SN3G-31-V103`); then sends the operation frame, the write start,
223 packets of 2-bit pixels and the refresh, polled until the frame answers
`09 03`. The firmware version only adds the official app's extras: a
trailing zero packet from version 501, and the middle 12,000 bytes repeated
for `SN60` / `SN3H-W` from 104 (both untried on a frame). Some frames also
answer Fudan's `00 D1` / `F0` protocol, which the app does not use.

## Layout and commands

- `InkframeCore/`: Swift package, the domain, with no Core NFC or UIKit.
  `APDU.swift` (responses and the `FrameLink` a write talks through),
  `VidaBay.swift` (command bytes, reply offsets, `VidaBayInfo`),
  `VidaBayScreen.swift` (panel colors and packing), `VidaBayWrite.swift` (the
  write, its `WriteStep`s and its `WriteOutcome`) and `Photo.swift`
  (`PhotoCrop`, the OKLab match and dither to the panel's colors). Tests use
  a model frame (`VidaBayWriteTests`) and check command bytes and outcomes.
  `swift test --package-path InkframeCore --scratch-path ~/build/inkframe/spm`.
- `App/`: the SwiftUI app (a synchronized folder: any file here is in the
  target), iOS 26 for Liquid Glass. `StudioView` is the one screen (card,
  Dots/Flat, glass bottom bar), `Studio` its model (photo, crop, render off
  the main thread), `PhotoStore` keeps the last photo and crop (Application
  Support, no backup), `PhotoRenderer` decodes, crops and makes the preview.
  `SendStage` is the full-screen send (outline, pour, result in place),
  `SendRun` its model (phases and endings, fed the write's steps through an
  `AsyncStream` so the write never waits for the screen), and `Hold` the
  hold's real-size geometry (`SnapFrame` in millimetres). `FrameScanner` is
  the Core NFC adapter: it runs one `FrameOperation` per scan and returns its
  `WriteOutcome`, or nil when no frame was reached. Debug builds take
  `-mockStage align|waiting|sending|drawing|shown|ask|interrupted|unsupported|noNFC`,
  or `-mockStage play` (with `-mockEnding ask`) for a whole send, to show the
  stage in the simulator, which has no NFC.
- `Config/`: Info.plist (AID list, export compliance) and entitlements, kept
  out of `App/` so they are not copied as resources.
- `Inkframe.xcodeproj`: hand-written, objectVersion 77. Simulator build:
  `xcodebuild -project Inkframe.xcodeproj -scheme Inkframe -destination 'generic/platform=iOS Simulator' -derivedDataPath ~/build/inkframe/sim build`.
- `tools/make-icon.swift`: regenerates the app icon.
- Releases are tagged `vX.Y.Z` on `main`. Signing and distribution live
  outside this repo.

## Current state

- v1.3: pick a photo, frame it on a tilted instant-photo card, Dots
  (serpentine Floyd-Steinberg) or Flat (nearest color), matched in OKLab with
  chroma counted 4 times so grays stay black and white. Send opens a
  full-screen stage: the frame's outline at real size in the screen's
  top-left corner (`Hold`: 460 ppi at 3x, tilted 45 degrees, its
  bottom-left corner 6 mm in and 28 mm down from the phone's top-left; not
  yet calibrated against a photo), the picture pouring into it while the
  packets go, and the result in place: shown, "Is your picture on the
  frame?" when the frame never confirmed, interrupted, unsupported (no
  answer to the opener, or the screen size the frame reported) or no NFC.
  No firmware gate since v1.3: only the screen size refuses a write.
- Known protocol quirk: the last packet goes as zeros, so the bottom row's
  160 leftmost pixels always show black.
