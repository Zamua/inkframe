import SwiftUI
import UIKit

/// A hidden diagnostic's text, to read on the phone, copy or share.
struct DiagnosticReport: Identifiable {
    let id = UUID()
    let title: String
    let text: String

    /// The app's version and build, and the iOS version.
    @MainActor static func aboutTheApp() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "App \(version) (\(build)), iOS \(UIDevice.current.systemVersion)"
    }
}

struct DiagnosticReportView: View {
    let report: DiagnosticReport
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
            .navigationTitle(report.title)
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
