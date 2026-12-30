import SwiftUI
import AppKit
import AlfosCore

/// Lists the native apps the Alfos harness can drive, derived live from the tool
/// registry (`Tools.all`) so the page never drifts as tools are added/removed.
struct AppsPane: View {
    private struct ConnectedApp: Identifiable {
        let id: String        // tool-id namespace, e.g. "mail"
        let name: String
        let icon: String
        let toolCount: Int
    }

    /// namespace → display name + SF Symbol. A namespace with no entry here is
    /// hidden (e.g. internal helpers), add a row when a new app is mapped.
    private static let appMeta: [String: (name: String, icon: String)] = [
        "mail":     ("Mail", "envelope.fill"),
        "cal":      ("Calendar", "calendar"),
        "reminder": ("Reminders", "checklist"),
        "note":     ("Notes", "note.text"),
        "contact":  ("Contacts", "person.crop.circle.fill"),
        "imessage": ("Messages", "message.fill"),
        "finder":   ("Finder", "folder.fill"),
        "photo":    ("Photos", "photo.on.rectangle"),
    ]

    private var apps: [ConnectedApp] {
        var counts: [String: Int] = [:]
        for t in Tools.all {
            let ns = String(t.id.prefix { $0 != "." })
            counts[ns, default: 0] += 1
        }
        return counts.compactMap { ns, n in
            guard let meta = Self.appMeta[ns] else { return nil }
            return ConnectedApp(id: ns, name: meta.name, icon: meta.icon, toolCount: n)
        }.sorted { $0.name < $1.name }
    }

    var body: some View {
        Form {
            Section {
                ForEach(apps) { app in
                    HStack(spacing: 10) {
                        Image(systemName: app.icon)
                            .foregroundStyle(.tint).frame(width: 22)
                        Text(app.name).font(.body.weight(.medium))
                        Spacer()
                        Text("\(app.toolCount) tool\(app.toolCount > 1 ? "s" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            } header: {
                Text("Connected apps")
            } footer: {
                Text("Native apps the Alfos harness drives via AppleScript / Apple Events. \"Connected\" means the harness ships tools for the app; the app must be installed and grant Automation (and, for keystroke-driven actions, Accessibility) permission on first use.")
            }
        }
        .formStyle(.grouped)
        // TODO (future): per-app enable/disable. Add a Toggle per row backed by a
        // `HarnessConfig.enabledApps` set; `HarnessRunner.run` would refuse a tool
        // whose namespace is disabled (audited as "app_disabled"). Lets the user opt
        // each app into Alfos explicitly ("activate this in Alfos or not") instead of
        // everything-on. Keep `apps` derived from Tools.all so it stays in sync.
    }
}
