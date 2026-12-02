import CoreGraphics
import Foundation
import InkframeCore
import Observation

/// One trip of the picture to a frame, as the send stage shows it: lining
/// up, waiting for the frame, the packets, the redraw, and how it ended.
@MainActor @Observable
final class SendRun: Identifiable {
    enum Phase: Equatable {
        case align
        case waiting
        /// The phone sees the frame; nothing is sent yet.
        case found
        case sending(sent: Int, of: Int)
        case drawing(since: Date)
        case finished(Ending)
    }

    enum Ending: Equatable {
        case shown
        /// Every packet went in and the redraw was asked for, but the frame
        /// never said it was done: only the person holding it can tell.
        case ask
        case interrupted
        case unsupported(FrameIdentity)
        case noNFC

        init(_ outcome: WriteOutcome) {
            switch outcome {
            case .shown: self = .shown
            case .unconfirmed: self = .ask
            case .interrupted: self = .interrupted
            case let .unsupported(identity): self = .unsupported(identity)
            }
        }
    }

    /// What goes to the frame, and how it looks on screen.
    let screen: VidaBayScreen
    let preview: CGImage
    private(set) var phase: Phase = .align
    /// The last send that reached a frame, exchange by exchange, for the
    /// hidden "Last send details".
    private(set) var details: DiagnosticReport?
    /// When each packet left, for the picture flowing into the frame.
    private(set) var packetTimes: [Date] = []

    init(screen: VidaBayScreen, preview: CGImage) {
        self.screen = screen
        self.preview = preview
    }

    /// Whether pixels may be in flight: while sending, and while the last
    /// ones land.
    var isMoving: Bool {
        switch phase {
        case .sending, .drawing: true
        default: false
        }
    }

    /// How much of the picture is on the frame, from 0 to 1.
    var sent: Double {
        switch phase {
        case .align, .waiting, .found: 0
        case let .sending(sent, count): Double(sent) / Double(max(count, 1))
        case .drawing, .finished: 1
        }
    }

    func send(with scanner: FrameScanner) async {
        guard FrameScanner.isAvailable else {
            phase = .finished(.noNFC)
            return
        }
        phase = .waiting
        packetTimes = []
        // The write never waits for the screen: the frame being found and the
        // write's steps queue up here and are shown in order, all of them
        // before the ending.
        let (events, feed) = AsyncStream.makeStream(of: Progress.self)
        let shown = Task { for await event in events { self.show(event) } }
        let sent = await scanner.run(Self.write(screen, events: feed), onFound: { feed.yield(.found) })
        feed.finish()
        await shown.value
        // No frame reached: the person cancelled, or it timed out. Back to
        // lining up.
        guard let sent else {
            phase = .align
            return
        }
        details = DiagnosticReport(title: "Last send details", text: SendLog.report(
            sent.exchanges, outcome: sent.outcome, context: [DiagnosticReport.aboutTheApp()]))
        phase = .finished(Ending(sent.outcome))
    }

    /// The answer to "Is your picture on the frame?".
    func confirmShown() { phase = .finished(.shown) }

    func lineUpAgain() { phase = .align }

    /// What the stage hears from a send, in order.
    private enum Progress: Sendable {
        case found
        case step(WriteStep)
    }

    private func show(_ event: Progress) {
        switch event {
        case .found: if phase == .waiting { phase = .found }
        case let .step(step): self.step(step)
        }
    }

    private func step(_ step: WriteStep) {
        switch step {
        case let .sending(index, count):
            // A packet the frame asked for again is not a new one.
            if packetTimes.count < index { packetTimes.append(.now) }
            phase = .sending(sent: index, of: count)
        case .refreshing:
            phase = .drawing(since: .now)
        }
    }

    /// What a write came to, and every exchange it took.
    private struct Sent: Sendable {
        let outcome: WriteOutcome
        let exchanges: [SendLog.Exchange]
    }

    /// The scan sheet keeps saying the frame was found, and to keep still,
    /// all the way to the redraw, with a tap now and then to say it again.
    private static func write(_ screen: VidaBayScreen, events: AsyncStream<Progress>.Continuation)
        -> FrameOperation<Sent> {
        { application, link, say in
            let recording = RecordingLink(link)
            let outcome = await FrameSend.run(screen, application: application, link: recording) { step in
                if let message = progress(step) { say(message) }
                if tapsToKeepStill(step) { SheetHaptics.keepStill() }
                events.yield(.step(step))
            }
            say(outcome == .shown ? "Done." : "Finished.")
            return Sent(outcome: outcome, exchanges: recording.exchanges)
        }
    }

    /// The scan sheet's message: every tenth of the packets, then the redraw.
    nonisolated private static func progress(_ step: WriteStep) -> String? {
        switch step {
        case let .sending(index, of: count):
            let percent = index * 100 / count
            return index == 1 || percent / 10 != (index - 1) * 100 / count / 10
                ? "\(FrameScanner.foundMessage)\nSending \(percent)%" : nil
        case .refreshing:
            return "Drawing it on your frame.\nKeep still until it says Done."
        }
    }

    /// A tap as the first packet goes, at each quarter of the picture after
    /// it, and as the redraw starts.
    nonisolated private static func tapsToKeepStill(_ step: WriteStep) -> Bool {
        switch step {
        case let .sending(index, of: count):
            index == 1 || (index < count && index * 4 / count != (index - 1) * 4 / count)
        case .refreshing:
            true
        }
    }

    #if DEBUG
    /// The stage without a frame, for simulator screenshots:
    /// `-mockStage align|waiting|found|sending|drawing|shown|ask|interrupted|unsupported|variant|noNFC`,
    /// or `-mockStage play` (and `-mockEnding ask`) to run a whole send.
    func mock(_ stage: String, ending: String?) {
        switch stage {
        case "waiting": phase = .waiting
        case "found": phase = .found
        case "sending": phase = .sending(sent: 90, of: 223)
        case "drawing": phase = .drawing(since: .now)
        case "shown": phase = .finished(.shown)
        case "ask": phase = .finished(.ask)
        case "interrupted": phase = .finished(.interrupted)
        case "unsupported": phase = .finished(.unsupported(.vidaBay(VidaBayInfo(
            firmware: "SN3G-31-V103", width: 240, height: 416, session: [0, 0, 0, 0]))))
        case "variant": phase = .finished(.unsupported(.vidaBayHeaderless))
        case "noNFC": phase = .finished(.noNFC)
        case "play": Task { await play(ending: ending == "ask" ? .ask : .shown) }
        default: phase = .align
        }
    }

    private func play(ending: Ending) async {
        try? await Task.sleep(for: .seconds(2.5))
        phase = .waiting
        try? await Task.sleep(for: .seconds(1.5))
        phase = .found
        try? await Task.sleep(for: .seconds(1))
        let count = 223
        for index in 1...count {
            step(.sending(index, of: count))
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(100))
        step(.refreshing)
        try? await Task.sleep(for: .seconds(7))
        phase = .finished(ending)
    }
    #endif
}
