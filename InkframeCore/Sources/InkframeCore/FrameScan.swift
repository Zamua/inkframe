/// One scan for a frame, from the scan sheet opening to its one result, apart
/// from Core NFC: what the scanner does at each thing the session reports.
///
/// Once the operation is talking to the frame, it alone decides the result.
/// A session that ends then (Core NFC's time limit, or Cancel) makes the
/// operation's commands fail as a lost link, so it still comes to a result
/// (a write before its refresh is interrupted, after it unconfirmed), and
/// that result is what the scan delivers. Before that, a session that ends
/// delivers nothing: no frame was reached.
public enum FrameScan: Sendable, Equatable {
    /// The sheet is up and no frame is in sight yet.
    case searching
    /// A frame was seen; the phone is connecting to it.
    case connecting
    /// The operation is talking to the frame.
    case running
    /// The result is delivered; whatever the session reports after is ignored.
    case ended

    /// What the session reported.
    public enum Event: Sendable, Equatable {
        /// Tags came into range.
        case detected(Tags)
        case connected
        case connectFailed
        /// The session ended: timed out, cancelled, or ended by the scanner.
        case sessionEnded
        /// The operation came to its result.
        case operationEnded
        /// The scan has gone long enough without a frame to suggest moving it.
        case searchHintDue
    }

    /// What came into range.
    public enum Tags: Sendable, Equatable {
        case oneFrame
        /// One tag that is not an ISO 7816 tag.
        case notAFrame
        case several
    }

    /// What the scanner does.
    public enum Effect: Sendable, Equatable {
        /// Ask for one tag at a time and look again.
        case restartPolling
        /// Tell the person the frame is found, before any command.
        case announceFound
        case connect
        case startOperation
        case showSearchHint
        /// Close the sheet, saying why when it is not a plain finish.
        case endSession(Failure?)
        /// The operation's result.
        case deliverResult
        /// No frame was reached.
        case deliverNothing
    }

    /// Why the scanner closed the sheet early.
    public enum Failure: Sendable, Equatable {
        case notAFrame
        case lostTheFrame
    }

    /// The state after `event`, and what to do about it, in order.
    public func next(_ event: Event) -> (FrameScan, [Effect]) {
        switch (self, event) {
        case (.searching, .detected(.oneFrame)): (.connecting, [.announceFound, .connect])
        case (.searching, .detected(.several)): (.searching, [.restartPolling])
        case (.searching, .detected(.notAFrame)): (.ended, [.endSession(.notAFrame), .deliverNothing])
        case (.searching, .searchHintDue): (.searching, [.showSearchHint])
        case (.searching, .sessionEnded), (.connecting, .sessionEnded): (.ended, [.deliverNothing])
        case (.connecting, .connected): (.running, [.startOperation])
        case (.connecting, .connectFailed): (.ended, [.endSession(.lostTheFrame), .deliverNothing])
        // The operation's commands now fail, and it still comes to a result.
        case (.running, .sessionEnded): (.running, [])
        case (.running, .operationEnded): (.ended, [.endSession(nil), .deliverResult])
        // Core NFC reports nothing else in these states; once ended, the
        // session's own ending after the scanner's is ignored.
        case (.searching, _), (.connecting, _), (.running, _), (.ended, _): (self, [])
        }
    }
}
