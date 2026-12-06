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
in Info.plist. Every command is `00 4A 00 00`, a length and a body. A send
first identifies the frame (`FrameDetector`: status query, then the info read
for firmware, screen size and session value), then hands it to the first
`FrameDriver` that can write to it. The one driver, `VidaBayDriver`, writes to
any firmware with a 400 x 400 screen (tested on `SN3G-31-V103` and
`SN3H-G-31-V100`): the lock ID
read, then the operation frame, the write start,
223 packets of 2-bit pixels and the refresh, polled until the frame answers
`09 03`. The packets follow whatever number each reply names, as VidaBay's
app does. The firmware version only adds a trailing zero packet from
version 501 (untried); the official app's middle-repeat rule is for NFC-A
frames, not this path. Chip `26 52`
drops the APDU header, which Core NFC refuses to send: it is identified
(`vidaBayHeaderless`) but has no driver, and a driver for it needs the
operator's go. Some frames also answer Fudan's `00 D1` / `F0` protocol, which
the app does not use.

## Layout and commands

- `InkframeCore/`: Swift package, the domain, with no Core NFC or UIKit.
  `APDU.swift` (responses, the `FrameLink` a write talks through, its
  `LinkAnswer`s and the `Unanswered` back-off every command shares),
  `Frame.swift` (`FrameIdentity`, `FrameDetector`, the `FrameDriver` protocol, `FrameSend` that runs identify then a driver,
  `WriteStep`, `WriteOutcome`), `VidaBay.swift` (command bytes, reply
  offsets, `VidaBayInfo`), `VidaBayDriver.swift` (the APDU write),
  `FrameProbe.swift` (the read-only identify probe and its text report),
  `SendLog.swift` (`RecordingLink` and the "Last send details" text),
  `FrameScan.swift` (one scan's lifecycle as states, events and effects,
  which `FrameScanner` carries out),
  `VidaBayScreen.swift` (panel colors and packing) and `Photo.swift`
  (`PhotoCrop`, the OKLab match and dither to the panel's colors). Tests use
  a model frame (`VidaBayDriverTests`) or a scripted link (`FrameTests`) and
  check command bytes and outcomes.
  `swift test --package-path InkframeCore --scratch-path ~/build/inkframe/spm`.
- `App/`: the SwiftUI app (a synchronized folder: any file here is in the
  target), iOS 26 for Liquid Glass. `StudioView` is the one screen (card,
  Dots/Flat, glass bottom bar), `Studio` its model (photo, crop, render off
  the main thread), `PhotoStore` keeps the last photo and crop (Application
  Support, no backup), `PhotoRenderer` decodes, crops and makes the preview.
  `Accent` is the one accent, warm ink (dark brown by day, off-white at
  night): Send's fill, the stage's main buttons and lines; everything else
  is neutral glass or secondary gray, so the photo is the only color.
  `SendStage` is the full-screen send (outline, pour, result in place),
  `SendRun` its model (phases and endings, fed the write's steps through an
  `AsyncStream` so the write never waits for the screen), `SheetHaptics`
  the haptics under the scan sheet, and `Hold` the
  hold's real-size geometry (`SnapFrame` in millimetres). `FrameScanner` is
  the Core NFC adapter: it runs one `FrameOperation` per scan and returns its
  result, or nil when no frame was reached. A session that ends while the
  operation runs (Core NFC's 60 s limit, Cancel) still returns the
  operation's result: its commands fail as a lost link. `IdentifyFrame` runs the probe
  (Send's long press, "Identify frame"); `SendRun` records each send
  through a `RecordingLink` for "Last send details" (same menu, memory
  only); both
  show in `DiagnosticReportView` to copy or share. `InboxPhoto` takes a
  photo another app hands over (Share → inkframe): Info.plist registers the
  app as a viewer of `public.image`, iOS copies the file into
  `Documents/Inbox` and opens the app (`onOpenURL`), and the copy is deleted
  once read. No share extension: one could not open the app without the
  responder-chain workaround.
  Debug builds take
  `-mockStage align|waiting|found|sending|drawing|shown|ask|interrupted|unsupported|variant|noNFC`,
  or `-mockStage play` (with `-mockEnding ask`) for a whole send, to show the
  stage in the simulator, which has no NFC; `-mockIdentify YES` shows the
  identify report for a model `26 52` frame, and `-mockLastSend YES` the
  details of a send to `MockFrame` that goes silent at packet 90.
- `Config/`: Info.plist (AID list, export compliance, the image document type) and entitlements, kept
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
- v1.4: identify, then drive (`FrameDetector`, `FrameDriver`), the same bytes
  on the wire for APDU frames; the hidden read-only "Identify frame" probe, to
  learn what an older frame answers before any driver is built for it.
- v1.4.1: a command left unanswered (Core NFC error 102) is sent again, up
  to 3 sendings, in the opener and the write (an app cannot set Core NFC's
  reply timeout; VidaBay's Android app waits 3 s per command); unanswered
  opener reads end as interrupted, not unsupported. 600 ms after connecting
  before the first command, as VidaBay's app waits. Packets follow the
  frame's named index with no status check (cap: 3 sendings per packet in
  all); the middle repeat is gone. Hidden "Last send details". Tested frames:
  `SN3G-31-V103` and `SN3H-G-31-V100` both write (the latter's v1.4 send
  dropped at about packet 90; v1.4.1 wrote it).
- v1.4.2: the app's name is lowercase, "inkframe", in its title, copy, NFC
  prompt and diagnostic reports, matching the home-screen name.
- v1.5.0: inkframe is in the share sheet. Share a photo from Photos (or an
  image from Files) to inkframe and the app opens with it on the card,
  framed whole, replacing the last photo; an idle send stage or report
  closes first.
- v1.5.1: the moment Core NFC sees a frame, before any command, the phone
  gives a firm tap and the scan sheet and stage say "Found your frame. Keep
  still", with a light tap when the first packet goes; after 10 s with no
  frame the sheet suggests moving it along the top of the phone (readers sit
  in different spots on different iPhones). The diagnostics moved to a menu
  at the top right, usable without a photo.
- v1.5.2: the lock ID read is sent again on silence like the write's
  commands, and a frame still silent after 3 sendings gets the operation
  frame anyway (nothing uses the lock ID; a refusal or lost link still
  stops). A 13 Pro send stalled there with Core NFC's ~1.3 s wait. The send
  stage fades its frame guide (and the close button) for 0.15 s before
  closing, so the guide never slides over the studio.
- v1.5.3: a command after the opener left unanswered is sent again after
  0.5 s, 1 s, then 1.5 s of quiet (4 sendings, about 8 s), not 150 ms: a
  send stalled at packet 129 for three quick sendings, and the same frame
  wrote cleanly on the next try, so it was the hold, not the frame. The
  found moment no longer relies on SwiftUI's sensory feedback, which was not
  felt under the scan sheet: `SheetHaptics` vibrates through the system
  sound server, then taps at the first packet, each quarter and the redraw.
  The sheet keeps "Found your frame. Keep still." to the redraw, and the
  stage shows it as a green pill by a green outline, above the sheet.
  Identify and Last send details are back on Send's long press, and stay
  in the top-right menu for when there is no photo.
- v1.5.4: the top-right menu is gone. Send's long press opens the
  diagnostics with or without a photo: with none, Send only looks off
  (gray label) and a tap does nothing. A toolbar `Menu` takes the glass
  style but not the prominent fill, so Send is red text on glass.
- v1.5.5: the red accent is gone for warm ink (`Accent`). Send is a plain
  `Button` again, a filled ink capsule (gray with no photo, where a tap does
  nothing), and its long press is a `contextMenu` with a custom preview (the
  bar would lift only the label off its glass). The gallery button is
  neutral glass; the placeholder and spinners are secondary gray.
- v1.5.6: the opener's status and info reads get the same back-off as
  every later command (`Unanswered`: 0.5 s, 1 s, then 1.5 s of quiet, 4
  sendings), not 150 ms: a frame answered the status query, then left the
  info read unanswered three quick times. The 600 ms settle stays (the
  first command answered every time). The interrupted ending adds: shift
  the frame a little along the top of the phone if it stops again.
- v1.5.7: Last send details names the frame's firmware and screen when
  its info read answered (the reply itself is cut short, so the version
  did not show). Identify already names them.
- v1.5.8: a session that ends mid-write (Core NFC's 60 s limit from the
  scan's start, or Cancel) ends the send as interrupted, or "Is your
  picture on the frame?" after the refresh, and its Last send details are
  kept. Before, the stage went back to lining up and the send's details
  were lost. An old session's late ending can no longer end a new scan.
- v1.5.9: a crop drag the system cancels (Home, a call, an edge pull) ends
  like a lift, so the preview renders and Send comes back; before, both
  stayed stuck until the next touch. A photo picked while an earlier one is
  still loading stays: the earlier one is dropped when it arrives. A stored
  crop decodes through its init, so a corrupt zoom stays within limits.
  Each command's function bytes are named once (`VidaBayProtocol.Function`)
  and parsed beside their builders; the same bytes go on the wire.
- Known protocol quirk: the last packet goes as zeros, so the bottom row's
  160 leftmost pixels always show black.
