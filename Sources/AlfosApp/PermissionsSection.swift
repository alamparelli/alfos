import SwiftUI
import AlfosCore

/// Settings → General → "Autonomy access". One-time TCC setup for the headless /
/// Mac-mini case: launchd automations run under the `alfos` helper identity, which
/// needs its OWN macOS permissions (an Automation/EventKit/Contacts grant given to
/// the cockpit, `Alfos.app`, does NOT cover them). We drive the `alfos` helper via
/// `DisclaimedRun` so the prompts and grants key to that identity, the same one
/// launchd uses, and therefore persist across app updates.
struct PermissionsSection: View {
    /// Onboarding already prints this explanation above the form, so it opts out
    /// of the footer to avoid repeating it. Settings shows it (the only copy there).
    var showsCaption: Bool = true

    @State private var results: [PermissionBootstrap.ScopeResult] = []
    @State private var running = false
    @State private var loaded = false

    var body: some View {
        Section {
            if !loaded {
                Text("Checking...").foregroundStyle(.secondary)
            } else {
                ForEach(results, id: \.id) { r in
                    HStack(spacing: 8) {
                        Image(systemName: icon(r.granted)).foregroundStyle(color(r.granted))
                        Text(r.label)
                        Spacer()
                        Text(r.detail).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            Button(action: runBootstrap) {
                HStack(spacing: 6) {
                    if running { ProgressView().controlSize(.small) }
                    Text(running ? "Requesting - approve each prompt..." : "Set up access...")
                }
            }
            .disabled(running)
        } header: {
            Text("Autonomy access")
        } footer: {
            if showsCaption {
                Text("Alfos drives your Mac's apps - Mail, Calendar, Reminders, Contacts, Notes, Messages, Finder - to run your automations on their own, even while Alfos is closed. macOS asks permission the first time each app is touched; if that happens while you're away (a scheduled run on a Mac mini, say), there's no one to approve it and the action is silently skipped. This grants them all in one pass, so nothing gets blocked later. Approve each prompt as it appears - you only do this once.")
            }
        }
        .onAppear { if !loaded { refresh(bootstrap: false) } }
    }

    private func icon(_ g: Bool?) -> String {
        g == true ? "checkmark.circle.fill" : (g == false ? "xmark.octagon.fill" : "questionmark.circle")
    }
    private func color(_ g: Bool?) -> Color {
        g == true ? .green : (g == false ? .red : .secondary)
    }

    private func runBootstrap() {
        running = true
        refresh(bootstrap: true)
    }

    /// Always goes through the embedded `alfos` helper, disclaimed, so the result
    /// reflects (and grants for) the autonomous identity, not the cockpit's.
    private func refresh(bootstrap: Bool) {
        let cmd = bootstrap ? "bootstrap-permissions" : "permissions"
        DispatchQueue.global(qos: .userInitiated).async {
            let out = DisclaimedRun.run(LooperEngine.alfosBinaryForLaunchd, [cmd, "--json"])
            let parsed = decode(out.stdout)
            DispatchQueue.main.async {
                if !parsed.isEmpty { results = parsed }
                loaded = true
                running = false
            }
        }
    }

    private func decode(_ s: String) -> [PermissionBootstrap.ScopeResult] {
        guard let data = s.data(using: .utf8),
              let r = try? JSONDecoder().decode([PermissionBootstrap.ScopeResult].self, from: data)
        else { return [] }
        return r
    }
}
