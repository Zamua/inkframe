#if DEBUG
import Foundation
import InkframeCore

/// A made-up frame for the simulator, which has no NFC: it answers the
/// opener as firmware `SN3H-G-31-V100` does, then the write up to
/// `silentFrom`, after which it stays connected and answers nothing.
struct MockFrame: FrameLink {
    var silentFrom = 90

    func transmit(_ command: [UInt8]) async throws -> APDUResponse {
        try await Task.sleep(for: .milliseconds(1))
        switch VidaBayProtocol.function(of: command) {
        case .statusQuery: return Self.reply([0x00, 0x00], data: [0x02])
        case .infoRead:
            let name = Array("SN3H-G-31-V100".utf8)
            let size: [UInt8] = [0x01, 0x90, 0x01, 0x90]
            return Self.response([0x90, 0x00, 0x01, 0x00, 0x03, 0x00] + name + [0x02] + size + [UInt8](repeating: 0, count: 7))
        case .lockIDRead: return Self.reply([0x01, 0x09], data: [UInt8](repeating: 0x11, count: 12))
        case .operation: return Self.reply([0x09, 0x00])
        case .writeStart: return Self.reply([0x09, 0x01], data: [0x00, 0x01])
        case .imagePacket:
            guard let index = VidaBayProtocol.packetIndex(of: command), index < silentFrom else { throw NoResponse() }
            return Self.reply([0x09, 0x02], data: [UInt8((index + 1) >> 8), UInt8((index + 1) & 0xFF)])
        case .refresh, nil: return APDUResponse(data: Data(), sw1: 0x6D, sw2: 0x00)
        }
    }

    private static func reply(_ function: [UInt8], data: [UInt8] = []) -> APDUResponse {
        let frame = [0x90, 0x00] + function + [UInt8(data.count + 1), 0x00] + data
        return response(frame + [UInt8](repeating: 0, count: 32 - frame.count))
    }

    /// The report of a send to this frame, as "Last send details" shows it.
    @MainActor static func lastSend() async -> DiagnosticReport {
        let link = RecordingLink(MockFrame())
        let outcome = await FrameSend.run(VidaBayScreen { _, _ in .white }, application: VidaBayProtocol.applicationID,
                                          link: link, pause: { _ in })
        return DiagnosticReport(title: "Last send details", text: SendLog.report(
            link.exchanges, outcome: outcome, context: [DiagnosticReport.aboutTheApp()]))
    }

    private static func response(_ frame: [UInt8]) -> APDUResponse {
        APDUResponse(data: Data([0x50, 0x20] + frame), sw1: 0x90, sw2: 0x00)
    }
}
#endif
