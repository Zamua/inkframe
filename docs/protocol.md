# How Inkframe talks to the frame

These are our own notes on the NFC protocol a VidaBay Snap frame speaks,
written for interoperability: enough to put a picture on a frame you own. They
come from watching how the frame answers and from interoperability analysis of
how the official app talks to it. No vendor code, binaries or documents are
included or quoted. Byte values are facts of the wire protocol.

## The frame

- A battery-free picture frame with a four-color E Ink panel (black, white,
  yellow, red). The phone's NFC field powers it while it takes a picture and
  redraws.
- An ISO 14443-4 (ISO-DEP) tag. Core NFC reports it as an ISO 7816 tag.
- Inkframe has been tested on firmware `SN3G-31-V103`, which reports a
  400 x 400 screen. It writes to any frame that answers the opener below and
  reports a 400 x 400 screen, whatever its firmware, and writes nothing to a
  screen of another size.

## Reaching it from Core NFC

- Session: `NFCTagReaderSession(pollingOption: .iso14443)`, with the
  `com.apple.developer.nfc.readersession.formats` entitlement set to `TAG`.
- Info.plist lists `D2760000850101` under
  `com.apple.developer.nfc.readersession.iso7816.select-identifiers`. That is
  the NFC Forum Type 4 NDEF application, which the frame answers to. Core NFC
  selects it before handing the tag over, and only reports tags that selected
  a listed application. Inkframe sends commands only to a tag that selected
  this one.
- Core NFC ends a reader session 60 seconds after it starts, so the write
  stops polling 50 seconds after the frame is found.
- A frame that stays connected but does not answer in time shows up as Core
  NFC's "tag response error" (code 102). During the redraw that is normal, and
  the write asks again. An app cannot set how long Core NFC waits for a
  reply, while the official Android app waits up to 3 seconds in the opener
  and 30 seconds during the write, so a reply that is merely slow fails only
  on an iPhone. Inkframe therefore sends a command left unanswered again
  (below).

## Framing

Every command is one APDU:

    00 4A 00 00  <length>  <body>

Most bodies are 32-byte frames: the function bytes, zeros, and, once the
operation is open, a 4-byte session value at the very end. Image packets are
the exception (below).

Replies are read with the status word joined back onto the data (Core NFC
splits it off), and offsets are counted from the third byte of that whole
reply. On the frame that skips a 2-byte prefix, so payload byte 0 starts the
reply frame:

| Payload bytes | Meaning |
| --- | --- |
| 0-1 | `90 00` when the frame accepted the command |
| 2-3 | The function the reply answers |
| 5 | Status: `00` is success |
| 6-7 | A big-endian number; in a write, the packet the frame wants next |

During the opener a reply counts as accepted when it carries `90 00` first or
last (where ISO 7816 puts it). During the write it must end in `90 00` and
its payload must start with `90 00`.

## Opening an operation

Every operation starts the same way, 100 ms after connecting:

1. **Status query**: `00 00 00 00 01`, then zeros. Payload bytes 2-3 are the
   chip ID and byte 5 the cipher type. Chip `26 52` marks a variant that
   drops the APDU header (see "The 26 52 variant"), so Inkframe stops there.
2. **Info read**: `00 4A 01 00`, then zeros. Payload bytes 6-19 are the
   firmware name in ASCII, padded with spaces; bytes 21-22 and 23-24 the
   screen's width and height, big-endian. The reply's last 4 bytes are the
   session value, S, which every later command ends with.
3. **Lock ID read**: `00 4A 01 09 00`, 23 zeros, S. The frame expects it
   before every operation. Inkframe reads it and does nothing with it.

A lost link here means the phone moved. A read left unanswered is sent again
150 ms later, up to 3 sendings in all; one still unanswered, like a lost
link, ends the attempt as interrupted, to try again. A reply without `90 00`
means a frame that does not speak this protocol.

### Identify, then drive

The status query and the info read are reads, and they are the same for
every frame, so they run once, before Inkframe picks how to write. What they
find is the frame's identity: a frame that takes APDUs (with its firmware and
screen), chip `26 52`, or unknown. Each way of writing (a driver) says which
identities it can write to, and the first that can gets the frame. Today there
is one driver, for frames that take APDUs and report a 400 x 400 screen; it
starts at the lock ID read. A frame no driver takes is reported as
unsupported, with what was found, and nothing is written.

### Firmware versions

The firmware's version is the number after the last hyphen of its name,
without the `V`: 103 for `SN3G-31-V103`. When that is not a number, the first
12 characters of the name are tried the same way. The official app changes two
details of the write by version, and Inkframe does the same:

- **Version 501 and up** takes a trailing packet after the last one (step 6).
- **`SN60` and `SN3H-W` firmware from version 104** takes the 12,000 bytes
  around the middle of the image twice (see "The image").

No frame with such firmware has been tried.

## Writing a picture

4. **Operation**: `00 4A 09 00 00 FF`, 22 zeros, S. Names the operation,
   "refresh screen". The reply must carry `90 00`; its status is not judged.
5. **Write start**: `00 4A 09 01 02`, the packet count (2 bytes, big-endian),
   21 zeros, S. The reply must have status `00` and ask for packet 1.
6. **Packets**, numbered from 1: `00 4A 09 02`, the packet number (2 bytes,
   big-endian), a 181-byte chunk (below), then one `00`. A 188-byte body with
   no session value. Each reply names the packet the frame wants next. It
   may ask for the same packet again; Inkframe sends it again at most twice
   in a row. After the last packet the frame asks for one past the end, and
   any number past the end is accepted. Firmware from version 501 then gets
   a trailing packet: the next number, 181 zeros and `00`. Its reply is not
   judged.
7. **Refresh**: after 100 ms, `00 4A 05 00`, 24 zeros, S. It starts the
   redraw and is sent again every 150 ms as a status poll, until a reply's
   function bytes are `09 03`. That reply's status is `00` when the picture
   is drawn. A reply too short to read, or none at all while the frame is
   busy redrawing, keeps the polls going.

A command of steps 4 to 6 left unanswered is sent again 150 ms later, up to
3 sendings in all, and the frame's reply decides what follows: a frame that
took a packet but answered too late asks for the next one. Anything else
unexpected before the refresh (a lost link, a refused command, a request for
a packet out of order, or a command unanswered 3 times) stops the write, and
the picture on the frame does not change: nothing is drawn until the
refresh. Once the refresh
has gone, the polls stop at `09 03`, a lost link, 250 polls or the 50-second
limit; without a `09 03`, Inkframe asks the person whether the picture is on
the frame.

| Step | Body |
| --- | --- |
| Status query | `00 00 00 00 01`, 27 zeros |
| Info read | `00 4A 01 00`, 28 zeros |
| Lock ID read | `00 4A 01 09 00`, 23 zeros, S |
| Operation | `00 4A 09 00 00 FF`, 22 zeros, S |
| Write start | `00 4A 09 01 02`, count, 21 zeros, S |
| Packet | `00 4A 09 02`, number, 181-byte chunk, `00` |
| Trailing packet (version 501 and up) | `00 4A 09 02`, count + 1, 182 zeros |
| Refresh / poll | `00 4A 05 00`, 24 zeros, S |

## The image

- 400 x 400 pixels at 2 bits each: black `00`, white `01`, yellow `10`, red
  `11`. No compression and no encryption.
- Order: rows from the top, each row from right to left, four pixels to a
  byte with the first in the high bits. Put another way, the picture turned
  270 degrees clockwise and packed column by column. 40,000 bytes in all.
- Packets: the bytes are cut into 180-byte chunks, each followed by the sum
  of its bytes modulo 256. The last chunk is sent as zeros of its own length,
  padded with `FF` to 180 bytes and then summed; a last chunk of exactly 180
  bytes goes as 180 zeros with no sum. That is what the frame is known to
  accept, so Inkframe keeps it byte for byte.
- A full picture is 223 packets. The last one carries only 40 bytes of the
  picture, sent as zeros, so the bottom row's 160 leftmost pixels always come
  out black.
- For `SN60` and `SN3H-W` firmware from version 104, the 40,000 bytes are sent
  as 52,000: the first half, then the 12,000 bytes centred on the middle (bytes
  14,000 to 25,999), then the second half. That is 289 packets.

## The 26 52 variant

A frame whose status reply names chip `26 52` takes the rest of the protocol
without the APDU header: each command is the 32-byte frame alone, starting
`00 4A`, and each reply still starts with `90 00`. Its write also differs:
before the picture it takes a table that sets the panel's drive timing, sent
in packets of its own, and its write start differs from the APDU variant's in
one flag byte.

A bare frame is not a well-formed APDU (its fifth byte is a zero followed by
more bytes), so Core NFC's ISO 7816 interface refuses to send it. Whether
these frames can be reached from an iPhone some other way is open. Inkframe
has no driver for them and writes nothing to them.

## Identify frame

Long-pressing "Send to frame" offers "Identify frame", a read-only diagnostic.
It sends the status query; a frame that takes APDUs then gets the info read,
and chip `26 52` gets the info read in each form a phone can send (inside an
APDU, as the bare frame, with its fifth byte made a length, and as its first
five bytes alone). Last comes Fudan's `00 D1` device-info read. It shows the
selected AID and the tag's historical bytes (which name the chip's maker and
model, not the one chip), each command, the raw reply or what happened instead (no answer, refused by Core
NFC, link lost), the chip and cipher, and what the frame was identified as,
as text to copy or share. It writes nothing and sends nothing anywhere.

The same menu has "Last send details": the last send that reached a frame,
exchange by exchange (each command named, the start of each reply, the time
each took), with counts of packets, re-sends and unanswered commands. Packet
data and the lock ID are not shown, and the details are kept in memory only.

## What Inkframe never sends

The same command family has operations that change a frame's settings, key,
registration or firmware. Inkframe never sends any of them, and they are not
described here.

## Other firmware

Some Snap frames also answer Fudan's NFC e-paper protocol, with a `00 D1`
device-info read and `F0` image commands, which open-source projects have
documented (below). From an iPhone, those image commands dropped the link on
a Snap, so Inkframe does not use them. Firmware updates delivered by the
official app can change the protocol; a frame that no longer answers the
opener, or reports a screen other than 400 x 400, gets nothing written.

## Holding the frame

The iPhone's NFC reader is at the top of its back. The frame coupled most
reliably with its bottom-left corner (seen from the front) at the phone's
top-right corner (seen from the back), tilted about 45 degrees, picture
facing the person holding the phone. The send screen draws that hold at real
size.

## Further reading

- https://github.com/niw/EPaperNFCSwift: Fudan's e-paper protocol from Swift
  and Core NFC (MIT).
- https://github.com/alt-core/nfc-eink: the same protocol in Python, with a
  table of known panels (MIT).
