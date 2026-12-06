@preconcurrency import CoreNFC
import Foundation
import InkframeCore

/// What to do with a connected frame: `application` is the AID Core NFC
/// selected, and `say` replaces the scan sheet's message.
typealias FrameOperation<Result: Sendable> = @Sendable (_ application: String?, CoreNFCLink,
                                                        _ say: @escaping @Sendable (String) -> Void) async -> Result

/// Core NFC side of the app: finds one ISO 7816 tag, connects, runs one
/// operation on it and ends the session. What it does at each thing the
/// session reports is `FrameScan`'s to decide; this class carries it out.
/// All its state lives on `queue`, which is also the session's delegate
/// queue.
final class FrameScanner: NSObject, NFCTagReaderSessionDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "inkframe.nfc")
    private var state = FrameScan.ended
    /// The open session; nil once it has ended.
    private var session: NFCTagReaderSession?
    private var operation: FrameOperation<any Sendable>?
    private var continuation: CheckedContinuation<(any Sendable)?, Never>?
    private var onFound: (@Sendable () -> Void)?
    /// The frame found, until the operation has it.
    private var found: (tag: NFCTag, iso: NFCISO7816Tag)?
    /// The operation's result, once it has one.
    private var result: (any Sendable)?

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
    /// and returns what it came to, even when the session ends while it runs
    /// (its commands then fail as a lost link). Nil when no frame was
    /// reached: the person cancelled, the scan timed out, or the tag was not
    /// a frame. `onFound` is called once the phone sees a frame, before it
    /// connects.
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
                self.found = nil
                self.result = nil
                self.state = .searching
                self.session = session
                session.alertMessage = message
                session.begin()
                let scan = ObjectIdentifier(session)
                self.queue.asyncAfter(deadline: .now() + Self.searchHintDelay) {
                    guard let current = self.session, ObjectIdentifier(current) == scan else { return }
                    self.handle(.searchHintDue)
                }
            }
        }
        return result as? Result
    }

    /// Moves the scan on and carries out what that takes. Runs on `queue`.
    private func handle(_ event: FrameScan.Event) {
        let (next, effects) = state.next(event)
        state = next
        for effect in effects { perform(effect) }
    }

    private func perform(_ effect: FrameScan.Effect) {
        switch effect {
        case .restartPolling:
            session?.alertMessage = "More than one tag in range. Use one frame at a time."
            session?.restartPolling()
        case .announceFound:
            SheetHaptics.found()
            session?.alertMessage = Self.foundMessage
            onFound?()
        case .connect:
            guard let session, let found else { return handle(.connectFailed) }
            session.connect(to: found.tag) { error in
                self.handle(error == nil ? .connected : .connectFailed)
            }
        case .startOperation:
            guard let operation, let found else { return handle(.operationEnded) }
            // Only Sendable values cross into the operation's task; the
            // session is reached through `self` on `queue`.
            let application = found.iso.initialSelectedAID
            let link = CoreNFCLink(tag: found.iso)
            self.found = nil
            Task {
                let outcome = await operation(application, link) { message in
                    self.queue.async { self.session?.alertMessage = message }
                }
                self.queue.async {
                    self.result = outcome
                    self.handle(.operationEnded)
                }
            }
        case .showSearchHint:
            session?.alertMessage = Self.searchHint
        case .endSession(.none):
            session?.invalidate()
        case .endSession(.notAFrame):
            session?.invalidate(errorMessage: "That tag is not a frame.")
        case .endSession(.lostTheFrame):
            session?.invalidate(errorMessage: "Lost the frame. Try again.")
        case .deliverResult:
            deliver(result)
        case .deliverNothing:
            deliver(nil)
        }
    }

    private func deliver(_ outcome: (any Sendable)?) {
        session = nil
        operation = nil
        onFound = nil
        found = nil
        result = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: any Error) {
        guard self.session === session else { return }
        self.session = nil
        handle(.sessionEnded)
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard tags.count == 1, let tag = tags.first else { return handle(.detected(.several)) }
        guard case let .iso7816(iso) = tag else { return handle(.detected(.notAFrame)) }
        found = (tag, iso)
        handle(.detected(.oneFrame))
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
