import InkframeCore
import SwiftUI
import UIKit

/// The hidden "Identify frame" diagnostic (long-press Send to frame): one
/// scan of read-only commands (`FrameProbe`) and a report to copy.
enum IdentifyFrame {
    @MainActor static func run(with scanner: FrameScanner) async -> IdentifyReport {
        guard FrameScanner.isAvailable else { return IdentifyReport(text: "This phone can't read NFC.") }
        let app = aboutTheApp()
        let text = await scanner.run({ application, link, say in
            say("Reading the frame. Keep still...")
            let steps = await FrameProbe.run(link)
            say("Done.")
            return FrameProbe.report(steps, context: [app, tag(application, historicalBytes: link.tag.historicalBytes)])
        }, message: "Identify frame (reads only). Hold the frame as for a send.")
        return IdentifyReport(text: text ?? "No frame was reached: the scan was cancelled or timed out.")
    }

    #if DEBUG
    /// The report from a made-up frame with chip `26 52`, for the simulator.
    @MainActor static func mock() async -> IdentifyReport {
        let steps = await FrameProbe.run(MockHeaderlessFrame(), pause: { _ in })
        let context = [aboutTheApp(), tag(VidaBayProtocol.applicationID, historicalBytes: Data([0x80, 0x31]))]
        return IdentifyReport(text: FrameProbe.report(steps, context: context))
    }

    private struct MockHeaderlessFrame: FrameLink {
        func transmit(_ command: [UInt8]) async throws -> APDUResponse {
            guard command == VidaBayProtocol.statusQuery else { return APDUResponse(data: Data(), sw1: 0x6D, sw2: 0x00) }
            return APDUResponse(data: Data([0x90, 0x00, 0x01, 0x02, 0x26, 0x52, 0x05, 0x01]), sw1: 0x90, sw2: 0x00)
        }
    }
    #endif

    @MainActor private static func aboutTheApp() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "App \(version) (\(build)), iOS \(UIDevice.current.systemVersion)"
    }

    /// The AID and the ATS historical bytes, which name the chip's maker and
    /// model, not the one chip.
    private static func tag(_ application: String?, historicalBytes: Data?) -> String {
        let historical = historicalBytes.map { FrameProbe.hex(Array($0)) } ?? "none"
        return "Core NFC: ISO 7816 tag, selected AID \(application ?? "none"), historical bytes \(historical)"
    }
}

struct IdentifyReport: Identifiable {
    let id = UUID()
    let text: String
}

struct IdentifyReportView: View {
    let report: IdentifyReport
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(report.text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Identify frame")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = report.text
                        copied = true
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    ShareLink(item: report.text)
                }
            }
        }
    }
}
