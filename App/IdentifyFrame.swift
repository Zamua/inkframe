import InkframeCore
import SwiftUI
import UIKit

/// The hidden "Identify frame" diagnostic (long-press Send to frame): one
/// scan of read-only commands (`FrameProbe`) and a report to copy.
enum IdentifyFrame {
    static let title = "Identify frame"

    @MainActor static func run(with scanner: FrameScanner) async -> DiagnosticReport {
        guard FrameScanner.isAvailable else { return DiagnosticReport(title: title, text: "This phone can't read NFC.") }
        let app = DiagnosticReport.aboutTheApp()
        let text = await scanner.run({ application, link, say in
            say("Reading the frame. Keep still...")
            let steps = await FrameProbe.run(link)
            say("Done.")
            let tag = tag(application, historicalBytes: link.tag.historicalBytes)
            return FrameProbe.report(steps, context: [app, tag])
        }, message: "Identify frame (reads only). Hold the frame as for a send.")
        return DiagnosticReport(title: title, text: text ?? "No frame was reached: the scan was cancelled or timed out.")
    }

    #if DEBUG
    /// The report from a made-up frame with chip `26 52`, for the simulator.
    @MainActor static func mock() async -> DiagnosticReport {
        let steps = await FrameProbe.run(MockHeaderlessFrame(), pause: { _ in })
        let tag = tag(VidaBayProtocol.applicationID, historicalBytes: Data([0x80, 0x31]))
        return DiagnosticReport(title: title, text: FrameProbe.report(steps, context: [DiagnosticReport.aboutTheApp(), tag]))
    }

    private struct MockHeaderlessFrame: FrameLink {
        func transmit(_ command: [UInt8]) async throws -> APDUResponse {
            guard command == VidaBayProtocol.statusQuery else { return APDUResponse(data: Data(), sw1: 0x6D, sw2: 0x00) }
            return APDUResponse(data: Data([0x90, 0x00, 0x01, 0x02, 0x26, 0x52, 0x05, 0x01]), sw1: 0x90, sw2: 0x00)
        }
    }
    #endif

    /// The AID and the ATS historical bytes, which name the chip's maker and
    /// model, not the one chip.
    private static func tag(_ application: String?, historicalBytes: Data?) -> String {
        let historical = historicalBytes.map { FrameProbe.hex(Array($0)) } ?? "none"
        return "Core NFC: ISO 7816 tag, selected AID \(application ?? "none"), historical bytes \(historical)"
    }
}
