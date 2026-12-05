import SwiftUI
import AppKit
import AlfosCore

/// IMAP archive accounts. Gmail can't be archived through Mail.app's AppleScript
/// layer (a scripted move/delete never removes the `\Inbox` label server-side),
/// so the user opts a Gmail account into archiving over IMAP. The app password is
/// written to the Keychain (human-entered, here); the harness reads it to run the
/// IMAP archive (`UID MOVE` out of INBOX). App password = no OAuth/CASA.
struct ArchivePane: View {
    @ObservedObject var model: CockpitModel
    @State private var mailName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var status: String?

    private var canAdd: Bool {
        !mailName.trimmed.isEmpty && !email.trimmed.isEmpty && !password.isEmpty
    }

    var body: some View {
        Form {
            // Gmail accounts found in Mail.app. Gmail can ONLY be archived over IMAP
            // (a scripted move never drops the \Inbox label), so each needs an app
            // password, this surfaces which are ready and which still need one,
            // instead of leaving the user to guess (and hit a runtime error).
            if !model.gmailAccounts.isEmpty {
                Section {
                    ForEach(model.gmailAccounts) { g in
                        HStack(spacing: 10) {
                            Image(systemName: "envelope.badge.fill").foregroundStyle(.red).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(g.mailAccountName).font(.body.weight(.medium))
                                Text(g.email).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.hasArchiveKey(for: g.email) {
                                Label("Ready", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green).font(.caption)
                            } else {
                                Button("Set app password") { prefill(g) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                } header: {
                    Text("Gmail accounts")
                } footer: {
                    Text("Detected in Mail.app. Gmail archives over IMAP (a Mail.app move never drops the \\Inbox label), so each needs a Google app password. Accounts marked \"Ready\" can be archived; the others can't until you add one below.")
                }
            }

            Section {
                if model.imapAccounts.isEmpty {
                    Text("No accounts configured. Mail moves/deletes can't archive Gmail - add a Gmail account here to archive it over IMAP instead.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.imapAccounts) { acc in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(acc.email).font(.body.weight(.medium))
                            Text("\(acc.mailAccountName) · \(acc.host):\(acc.port)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.hasArchiveKey(for: acc.email) {
                            Label("Key set", systemImage: "key.fill")
                                .foregroundStyle(.green).font(.caption)
                        } else {
                            Label("No password", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.accentColor).font(.caption)
                        }
                        Button(role: .destructive) { model.removeImapAccount(acc); status = "Removed \(acc.email)." } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("IMAP archive accounts")
            } footer: {
                Text("Gmail never drops the inbox label through Mail.app scripting, so the harness removes \\Inbox directly on the server over IMAP. Other providers (iCloud, generic IMAP) archive via Mail and don't need an entry here.")
            }

            Section {
                TextField("Mail.app account name", text: $mailName)
                TextField("Email (IMAP login)", text: $email)
                SecureField("App password", text: $password)
                Button("Add account", action: add).disabled(!canAdd)
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Add account")
            } footer: {
                Text("The Mail.app account name links the credential to the harness (e.g. \"Work Gmail\"). Use a Google app password - it requires 2-step verification and avoids OAuth. It is stored in your macOS Keychain, never in config files.")
            }
        }
        .formStyle(.grouped)
        .onAppear { model.discoverGmailAccounts() }
    }

    /// Tapping a detected Gmail account drops its name/email into the form so the
    /// user only has to paste the app password.
    private func prefill(_ g: MailAccounts.Info) {
        mailName = g.mailAccountName
        email = g.email
        password = ""
        status = "Paste the Google app password for \(g.email) below, then Add account."
    }

    private func add() {
        let e = email.trimmed
        do {
            try model.addImapAccount(mailAccountName: mailName.trimmed, email: e, password: password)
        } catch {
            status = "Keychain error: \(error)"
            return
        }
        mailName = ""; email = ""; password = ""
        status = "Saved \(e) - password stored in Keychain."
    }
}
