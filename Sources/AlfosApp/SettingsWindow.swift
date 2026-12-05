import SwiftUI
import AppKit
import AlfosCore

// Settings window: a NavigationSplitView with a sidebar of Label(title, systemImage:) rows and
// grouped Form/Section detail panes, orange tint. Opened from the cockpit
// footer gear (this app is a menu-bar accessory, so it's a dedicated Window
// scene rather than the standard Settings scene).

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case policy = "Policy"
    case automations = "Automations"
    case connect = "Connect"
    case apps = "Apps"
    case audit = "Audit"
    case archive = "Archive"
    case data = "Data"
    case help = "Help"
    case about = "About"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general:    return "slider.horizontal.3"
        case .policy:     return "shield.lefthalf.filled"
        case .automations: return "clock.arrow.circlepath"
        case .connect:    return "puzzlepiece.extension.fill"
        case .apps:       return "square.grid.2x2.fill"
        case .audit:      return "list.bullet.rectangle"
        case .archive:    return "archivebox.fill"
        case .data:       return "externaldrive"
        case .help:       return "questionmark.circle"
        case .about:      return "info.circle"
        }
    }

    /// Sidebar grouping: tool configuration on one side, automations cleanly on
    /// their own, app housekeeping last. Order here is the order shown.
    struct Group: Identifiable {
        let title: String
        let sections: [SettingsSection]
        var id: String { title }
    }
    static let groups: [Group] = [
        Group(title: "Tools",       sections: [.policy, .connect, .apps, .archive, .audit]),
        Group(title: "Automations", sections: [.automations]),
        Group(title: "App",         sections: [.general, .data, .help, .about]),
    ]
}

struct SettingsView: View {
    @ObservedObject var model: CockpitModel
    @State private var selection: SettingsSection? = .policy

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SettingsSection.groups) { group in
                    Section(group.title) {
                        ForEach(group.sections) { section in
                            Label(section.rawValue, systemImage: section.icon).tag(section)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
        } detail: {
            detail(selection ?? .policy)
                .navigationTitle((selection ?? .policy).rawValue)
        }
        .frame(minWidth: 580, minHeight: 400)
        .tint(Color.accentColor)
        // Deep-link target: the popup posts a section name (e.g. "Automations")
        // before opening this window, the scene is created once, so a
        // notification is the channel.
        .onReceive(NotificationCenter.default.publisher(for: .alfosOpenSettingsSection)) { note in
            if let raw = note.object as? String, let section = SettingsSection(rawValue: raw) {
                selection = section
            }
        }
    }

    @ViewBuilder private func detail(_ section: SettingsSection) -> some View {
        switch section {
        case .general:    GeneralPane(model: model)
        case .policy:     PolicyPane(model: model)
        case .automations: AutomationsPane(model: model)
        case .connect:    ConnectPane()
        case .apps:       AppsPane()
        case .audit:      AuditPane()
        case .archive:    ArchivePane(model: model)
        case .data:       DataPane()
        case .help:       HelpPane()
        case .about:      AboutPane()
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var model: CockpitModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            #if DEBUG
            // Release auto-presents the guide once on first launch (MenuBarLabel);
            // this manual reopen is a dev convenience, so it's compiled out of prod.
            Section {
                Button {
                    OnboardingState.reset()
                    openWindow(id: "onboarding")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Reset & show onboarding", systemImage: "sparkles")
                }
            } header: {
                Text("Onboarding (dev)")
            } footer: {
                Text("Clears the first-launch sentinel and reopens the setup guide. Dev builds only.")
            }
            #endif

            Section {
                Toggle("Launch Alfos at login",
                       isOn: Binding(get: { model.launchAtLogin },
                                     set: { model.setLaunchAtLogin($0) }))
            } header: {
                Text("Startup")
            } footer: {
                Text("Keeps the cockpit in the menu bar after a restart - approvals and automations stay visible. Automations themselves run via launchd either way; this only controls the cockpit.")
            }

            CommandLineToolSection()

            NotificationsSection(model: model)
            PermissionsSection()

            Section {
                Button {
                    SupportContact.open()
                } label: {
                    Label("Support", systemImage: "lifepreserver")
                }
            } header: {
                Text("Help")
            } footer: {
                Text("Opens an email to the Alfos team, pre-filled with your version. Questions, bug reports, anything.")
            }
        }
        .formStyle(.grouped)
    }
}

/// "Command line tool" row: symlinks `~/.local/bin/alfos` to the helper in this bundle.
private struct CommandLineToolSection: View {
    @State private var status = InstallLocation.cliSymlinkStatus
    @State private var caption: String?

    var body: some View {
        Section {
            LabeledContent("Command line tool") {
                Text(status).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Button("Install command line tool", action: install)
                .disabled(InstallLocation.refusesWiring)
            if InstallLocation.refusesWiring {
                Text(InstallLocation.moveFirstMessage).font(.caption).foregroundStyle(.secondary)
            } else if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Command line")
        }
    }

    private func install() {
        do {
            _ = try InstallLocation.installCLISymlink()
            caption = "Installed at ~/.local/bin/alfos. Add ~/.local/bin to your PATH if your shell does not find it."
        } catch {
            caption = error.localizedDescription
        }
        status = InstallLocation.cliSymlinkStatus
    }
}

/// Targets for the autonomous notify tools. `mail.notify` and `imessage.notify`
/// can ONLY reach these owner-configured destinations, that single-recipient
/// constraint is what keeps them low-stakes (effect=create, no approval queue),
/// so an unattended loop can push you an alert without waiting on an approval.
/// Local @State commits on submit / focus loss so config.json isn't rewritten
/// on every keystroke.
private struct NotificationsSection: View {
    @ObservedObject var model: CockpitModel
    @State private var email = ""
    @State private var handle = ""

    var body: some View {
        Section {
            TextField("Email", text: $email, prompt: Text("you@example.com"))
                .textContentType(.emailAddress)
                .onSubmit { model.setNotifyEmail(email) }
            if model.notifyEmail.trimmed.isEmpty {
                Label("Email notify is off until an address is set", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("iMessage handle", text: $handle, prompt: Text("+32... or Apple-ID email"))
                .onSubmit { model.setNotifyIMessageHandle(handle) }
            if handle.trimmed.isEmpty {
                Label("iMessage notify is off until a handle is set", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Default ask channel", selection: Binding(
                get: { model.askChannel },
                set: { model.setAskChannel($0) })) {
                ForEach(AskChannels.all, id: \.id) { Text($0.displayName).tag($0.id) }
            }
            Picker("Mail question cleanup", selection: Binding(
                get: { model.askCleanup },
                set: { model.setAskCleanup($0) })) {
                Text("Archive out of inbox").tag("archive")
                Text("Delete (Trash)").tag("delete")
                Text("Leave in place").tag("off")
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Where autonomous agents push alerts. mail.notify emails you; imessage.notify texts you. Both reach ONLY these targets, which is why they run without an approval. The ask channel is where an automation's questions go when it doesn't pick one; you answer by replying (mail/iMessage) or in the cockpit. Press Return to save each field.")
        }
        .onAppear {
            email = model.notifyEmail
            handle = model.notifyIMessageHandle
        }
        // Commit on focus loss too (window close / tab switch), not just Return.
        .onDisappear {
            if email != model.notifyEmail { model.setNotifyEmail(email) }
            if handle != model.notifyIMessageHandle { model.setNotifyIMessageHandle(handle) }
        }
    }
}

private struct DataPane: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Location") {
                    Text(ConfigDir.url.path)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([ConfigDir.url])
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("The shared directory the cockpit, the alfos CLI, and the MCP shim all read and write - audit journal, pending queue, and config. The audit trail itself is in the Audit tab.")
            }
        }
        .formStyle(.grouped)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct AboutPane: View {
    @ObservedObject private var updater = UpdaterManager.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "-"
        let b = info?["CFBundleVersion"] as? String ?? "-"
        return "\(v) (\(b))"
    }

    private var noticesURL: URL? {
        Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 30)).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alfos").font(.title3.weight(.semibold))
                        Text("Auditable agent for your Mac").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                LabeledContent("Version", value: version)
                LabeledContent("Harness tools", value: "\(Tools.all.count)")
            } footer: {
                Text("OSAScript harness driving native Mac apps, gated by approval + audit. Distributed as a Developer ID app outside the Mac App Store.")
            }
            Section {
                Text("Free and open source (MIT)")
                Link("Source on GitHub", destination: URL(string: "https://github.com/alamparelli/alfos")!)
                Button("Third-party notices") {
                    if let url = noticesURL { NSWorkspace.shared.open(url) }
                }
                .disabled(noticesURL == nil)
            } header: {
                Text("Open source")
            }
            Section {
                Button("Check for Updates...") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                if updater.updateAvailable {
                    LabeledContent("Update available",
                                   value: updater.availableVersion ?? "-")
                        .foregroundStyle(.tint)
                }
            } header: {
                Text("Updates")
            }
        }
        .formStyle(.grouped)
    }
}
