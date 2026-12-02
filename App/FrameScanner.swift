@preconcurrency import CoreNFC
import Foundation
import InkframeCore

/// What to do with a connected frame: `application` is the AID Core NFC
/// selected, and `say` replaces the scan sheet's message.
typealias FrameOperation<Result: Sendable> = @Sendable (_ application: String?, CoreNFCLink,
                                                        _ say: @escaping @Sendable (String) -> Void) async -> Result

/// Core NFC side of the app: finds one ISO 7816 tag, connects, runs one
/// operation on it and ends the session. All session state lives on `queue`,
/// which is also the session's delegate queue.
final class FrameScanner: NSObject, NFCTagReaderSessionDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "inkframe.nfc")
    private var session: NFCTagReaderSession?
    private var operation: FrameOperation<any Sendable>?
    private var continuation: CheckedContinuation<(any Sendable)?, Never>?
    private var onFound: (@Sendable () -> Void)?
    /// Whether this scan has seen a frame yet.
    private var sawFrame = false

    /// Said on the scan sheet the moment the phone sees a frame, before any
    /// command: the hold is right, so the person can stop moving.
    static let foundMessage = "Found your frame. Keep still."
    /// Said when no frame has turned up after `searchHintDelay`: readers sit
    /// in different spots on different iPhones.
    static let searchHint = "No frame yet. Move it slowly along the top of the phone, behind it."
    static let searchHintDelay: TimeInterval = 10

    /// Whether this device can read NFC tags at all.
    static var isAvailable: Bool { NFCTagReaderSession.readingAvailable }

    /// Shows the system scan sheet, runs `operation` on the first frame found
    /// and returns what it came to. Nil when no frame was reached: the person
    /// cancelled, the scan timed out, or the tag was not a frame. `onFound`
    /// is called once the phone sees a frame, before it connects.
    func run<Result: Sendable>(_ operation: @escaping FrameOperation<Result>,
                               message: String = "Frame behind the phone, tilted, its bottom-left corner at the top left. Keep still.",
                               onFound: @escaping @Sendable () -> Void = {})
        async -> Result? {
        guard NFCTagReaderSession.readingAvailable else { return nil }
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<(any Sendable)?, Never>) in
            queue.async {
                guard self.continuation == nil,
                      let session = NFCTagReaderSession(pollingOption: .iso14443, delegate: self, queue: self.queue)
                else {
                    continuation.resume(returning: nil)
                    return
                }
                self.operation = { application, link, say in await operation(application, link, say) }
                self.continuation = continuation
                self.onFound = onFound
                self.sawFrame = false
                self.session = session
                session.alertMessage = message
                session.begin()
                let scan = ObjectIdentifier(session)
                self.queue.asyncAfter(deadline: .now() + Self.searchHintDelay) {
                    guard let current = self.session, ObjectIdentifier(current) == scan, !self.sawFrame else { return }
                    current.alertMessage = Self.searchHint
                }
            }
        }
        return result as? Result
    }

    /// Delivers the outcome once; later calls (the invalidation that follows
    /// our own `invalidate()`) are ignored. Runs on `queue`.
    private func finish(_ outcome: (any Sendable)?) {
        session = nil
        operation = nil
        onFound = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: any Error) {
        finish(nil)
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard tags.count == 1, let found = tags.first else {
            session.alertMessage = "More than one tag in range. Use one frame at a time."
            session.restartPolling()
            return
        }
        guard case let .iso7816(tag) = found else {
            session.invalidate(errorMessage: "That tag is not a frame.")
            finish(nil)
            return
        }
        sawFrame = true
        SheetHaptics.found()
        session.alertMessage = Self.foundMessage
        onFound?()
        // Only Sendable values cross into the completion handler and the
        // operation's task; the session is reached through `self` on `queue`.
        let application = tag.initialSelectedAID
        let link = CoreNFCLink(tag: tag)
        guard let operation else { session.invalidate(); return }
        session.connect(to: found) { error in
            if error != nil {
                self.session?.invalidate(errorMessage: "Lost the frame. Try again.")
                self.finish(nil)
                return
            }
            Task {
                let outcome = await operation(application, link) { message in
                    self.queue.async { self.session?.alertMessage = message }
                }
                self.queue.async {
                    self.session?.invalidate()
                    self.finish(outcome)
                }
            }
        }
    }
}

/// One connected tag as a `FrameLink`.
struct CoreNFCLink: FrameLink, @unchecked Sendable {
    let tag: NFCISO7816Tag

    /// Core NFC's "tag response error" (102): the frame stayed connected but
    /// did not answer in time. Every other failure ends the link.
    func transmit(_ command: [UInt8]) async throws -> APDUResponse {
        guard let apdu = NFCISO7816APDU(data: Data(command)) else { throw UnsendableCommand() }
        do {
            let (data, sw1, sw2) = try await tag.sendCommand(apdu: apdu)
            return APDUResponse(data: data, sw1: sw1, sw2: sw2)
        } catch let error as NFCReaderError where error.code == .readerTransceiveErrorTagResponseError {
            throw NoResponse()
        }
    }
}
