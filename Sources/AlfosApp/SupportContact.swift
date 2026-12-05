import AppKit
import Foundation

/// One place to reach a human. Opens the issue tracker (through the alfos.ai redirect)
/// and copies the app and OS version to the clipboard so a report can be pasted with
/// the basics attached. Shared by the Settings "Support" button and the cockpit footer one.
enum SupportContact {
    static let issuesURL = URL(string: "https://alfos.ai/issues")!
    static let docsURL = URL(string: "https://alfos.ai/docs")!

    static func open() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString

        let diagnostics = "Alfos \(version) (\(build)), macOS \(os)"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(diagnostics, forType: .string)

        NSWorkspace.shared.open(issuesURL)
    }
}
