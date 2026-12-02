# Inkframe

An unofficial, offline iOS app that puts your own photos on VidaBay Snap NFC
e-ink frames.

## Status and compatibility

- Tested on VidaBay Snap frames on firmware **SN3G-31-V103** and
  **SN3H-G-31-V100**, both with a **400 x 400 four-color** panel (black,
  white, yellow, red).
- Other firmware that answers the same handshake should work. The app reads
  the screen size from the frame and draws for 400 x 400; a frame that reports
  another size, or doesn't answer the handshake, gets nothing written, and the
  app says so.
- Frames with chip 26 52 use a variant of the protocol that the app can't
  write to yet. Press and hold Send to frame (or open the menu at the top
  right) for "Identify frame", to see read-only what a frame answers, or
  "Last send details", to see how the last send went.
- To send a photo from Photos (or an image from Files), tap Share, then
  inkframe: the app opens with that photo on the card.
- Not on the App Store. Build it yourself (below).

## Privacy

- No network access of any kind, no analytics, no accounts, no third-party
  SDKs.
- Your photos never leave the phone. They are cropped and converted on the
  device and go straight to the frame over NFC.
- The app keeps the last photo and how you framed it in its own storage, left
  out of backups, so it opens where you left it. It keeps the pixels only:
  location and camera details are dropped, and the copy iOS hands over when
  you share a photo to the app is deleted as soon as it is read.

## Building

You need a Mac with Xcode 26, an iPhone with NFC on iOS 26 or later, and an
Apple developer team that can sign the NFC Tag Reading capability.

1. Open `Inkframe.xcodeproj`.
2. Under Signing & Capabilities, choose your team and change the bundle
   identifier to one of your own.
3. Run the `Inkframe` scheme on your iPhone. The simulator builds and runs the
   photo screen, but it has no NFC.

The protocol and image code is a Swift package that tests on a Mac:

    swift test --package-path InkframeCore

## Disclaimer

Inkframe is an independent project, not affiliated with or endorsed by
VidaBay. Use it at your own risk: sending a picture replaces the one on the
frame.

## License

MIT. See [LICENSE](LICENSE).
