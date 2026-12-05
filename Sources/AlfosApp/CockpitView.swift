import SwiftUI
import AppKit
import AlfosCore

// The menu-bar popup, the cockpit's glanceable surface. Two tabs:
// Approvals (queued actions + proposed rules, the "waiting on the human" side)
// and Automations (the looper engine's loops, with one-click quick actions).
// Editing/configuration lives in Settings; the popup stays read-and-act.

enum CockpitTab: String, CaseIterable {
    case approvals = "Approvals"
    case automations = "Automations"
}

struct CockpitView: View {
    @ObservedObject var model: CockpitModel
    @Environment(\.openWindow) private var openWindow
    @State private var tab: CockpitTab = .approvals
    @Namespace private var tabNS

    /// Total cards on the approvals tab: pending questions + queued actions.
    private var totalItems: Int {
        model.pendingQuestions.count + model.pending.count
    }

    var body: some View {
        VStack(spacing: 0) {
            #if DEBUG
            debugBanner
            #endif
            if InstallLocation.refusesWiring {
                locationBanner
            }
            header
            tabBar
            Divider().opacity(0.4)
            Group {
                switch tab {
                case .approvals:   approvalsContent
                case .automations: AutomationsTabView(model: model)
                }
            }
            Divider().opacity(0.4)
            footer
        }
        .frame(width: 400)
        .background(.regularMaterial)
        .onAppear {
            // Open on what needs the human: approvals if any wait, else the
            // automations overview. The badge follows the same logic.
            tab = model.attentionCount > 0 ? .approvals : .automations
            model.refresh()
        }
    }

    private func openSettings(_ section: String) {
        NotificationCenter.default.post(name: .alfosOpenSettingsSection, object: section)
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: non-prod banner

    #if DEBUG
    /// Loud marker so a debug build is never mistaken for the shipped app.
    /// Compiled out of release.
    private var debugBanner: some View {
        Text("DEBUG BUILD")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(Color.red)
    }
    #endif

    /// Shown when the app runs translocated or outside /Applications: connecting
    /// agents and scheduling automations are refused until it is moved.
    private var locationBanner: some View {
        Text(InstallLocation.bannerText)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(Color.orange)
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [.orange, .orange.opacity(0.65)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 30, height: 30)
                    .shadow(color: .orange.opacity(0.3), radius: 3, y: 1)
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Alfos").font(.system(.headline, design: .rounded))
                Text(model.autonomyMode.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(model.autonomyMode.tint)
            }
            Spacer()
            Button { model.refresh() } label: {
                Image(systemName: "arrow.clockwise").font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: tab bar

    private var tabBar: some View {
        HStack(spacing: 2) {
            tabButton(.approvals, count: model.attentionCount, tint: .orange)
            tabButton(.automations, dot: model.automationFailures > 0, tint: .red)
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.055)))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func tabButton(_ t: CockpitTab, count: Int = 0, dot: Bool = false, tint: Color) -> some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { tab = t }
        } label: {
            HStack(spacing: 5) {
                Text(t.rawValue)
                    .font(.caption.weight(tab == t ? .semibold : .medium))
                    .foregroundStyle(tab == t ? .primary : .secondary)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(tint.gradient))
                } else if dot {
                    Circle().fill(tint).frame(width: 6, height: 6)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background {
                if tab == t {
                    Capsule()
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "cockpit.tab", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: approvals tab

    @ViewBuilder private var approvalsContent: some View {
        if totalItems == 0 {
            emptyState
        } else if totalItems <= 3 {
            // ≤3 cards: size to content (no scroll) so the popup height is
            // dynamic and cards are never clipped, heights vary (the email
            // preview expands), so any fixed estimate would cut them off.
            cardStack
        } else {
            // >3 cards: cap the height and scroll. GOTCHA: a bare ScrollView
            // inside a content-sized MenuBarExtra(.window) reports an ideal
            // height of 0 and collapses, pin an explicit height so it shows.
            ScrollView { cardStack }
                .frame(height: 420)
        }
    }

    /// Pending questions first, then the one-shot action queue. Section labels
    /// appear only when both kinds are present, so a pure action queue reads
    /// exactly as before.
    private var cardStack: some View {
        VStack(spacing: 8) {
            if !model.pendingQuestions.isEmpty {
                sectionLabel("Questions", systemImage: "questionmark.bubble.fill",
                             tint: .teal, count: model.pendingQuestions.count)
                ForEach(model.pendingQuestions) { CockpitQuestionCard(question: $0, model: model) }
            }
            if !model.pending.isEmpty {
                if !model.pendingQuestions.isEmpty {
                    sectionLabel("Actions to approve", systemImage: "bolt.fill",
                                 tint: .orange, count: model.pending.count)
                        .padding(.top, 4)
                }
                ForEach(model.pending) { ApprovalCard(p: $0, model: model) }
            }
        }
        .padding(12)
    }

    private func sectionLabel(_ title: String, systemImage: String, tint: Color, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.caption2).foregroundStyle(tint)
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("\(count)").font(.caption2.weight(.bold)).foregroundStyle(tint)
            Spacer()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 34))
                .foregroundStyle(.green.gradient)
            Text("All clear").font(.callout.weight(.medium))
            Text("No actions awaiting approval")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 10) {
            // Context-aware settings gear: deep-links to the section that matches
            // the active tab, Automations tab → Automations, Approvals → General.
            Button {
                openSettings(tab == .automations ? "Automations" : "General")
            } label: {
                Image(systemName: "gearshape").font(.callout)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(tab == .automations ? "Automation settings" : "Settings")

            if let last = model.lastResult {
                Text(Self.discreetStatus(last))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.35), value: last)
            } else {
                Spacer()
            }

            Button { SupportContact.open() } label: {
                Image(systemName: "lifepreserver").font(.callout)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Support")

            Button { NSApplication.shared.terminate(nil) } label: {
                Image(systemName: "power").font(.callout)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Quit Alfos")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    /// The footer status line, made unobtrusive: drop the leading status emoji
    /// (it still prefixes `model.lastResult`, which drives the attention state)
    /// and swap the " - " separator for a thin middot.
    private static func discreetStatus(_ s: String) -> String {
        var t = Substring(s)
        while let f = t.first, !(f.isLetter || f.isNumber) { t = t.dropFirst() }
        return String(t).replacingOccurrences(of: " - ", with: " · ")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension Notification.Name {
    /// Posted by the popup to deep-link the Settings window onto a section
    /// (object = SettingsSection rawValue). The Window scene is created once,
    /// so a notification is the simplest cross-scene channel.
    static let alfosOpenSettingsSection = Notification.Name("alfos.openSettingsSection")
}

// MARK: - Approval card

struct ApprovalCard: View {
    let p: PendingAction
    @ObservedObject var model: CockpitModel
    @Environment(\.openWindow) private var openWindow
    @State private var rejecting = false
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: toolIcon(p.tool))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(toolTint(p.tool).gradient))
                Text(p.tool).font(.system(.subheadline, design: .rounded).weight(.semibold))
                if p.tool.contains("delete") || p.tool.contains("send") {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(.orange)
                }
                Spacer()
                Text(relativeTime(p.createdAt)).font(.caption2).foregroundStyle(.secondary)
            }

            // Condensed one-line arg summary (values, most-relevant first), the
            // boxed key/value table was the main height hog with a long queue.
            if !p.args.isEmpty {
                Text(argSummary(p.args))
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let preview = p.preview {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                    Text(preview).font(.caption.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.orange)
            }

            // The card stays compact: the full arg table, impact preview and
            // complete email body are read in the resizable detail window, not
            // expanded inline (which pushed everything vertical). Keyed by id so
            // re-opening the same action focuses the existing window.
            Button {
                openWindow(id: "approval-detail", value: p.id)
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Details", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.caption2)
            }
            .buttonStyle(.link)

            if rejecting {
                TextField("Reason (optional)", text: $reason)
                    .textFieldStyle(.roundedBorder).font(.caption).controlSize(.small)
                HStack(spacing: 8) {
                    Button(role: .destructive) {
                        model.reject(p, reason: reason); rejecting = false; reason = ""
                    } label: {
                        Label("Confirm", systemImage: "xmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                    Button("Cancel") { rejecting = false; reason = "" }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Button { model.approve(p) } label: {
                        Label("Approve", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.green).controlSize(.small)
                    Button { rejecting = true } label: {
                        Label("Reject", systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).tint(.red).controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(toolTint(p.tool).opacity(0.22), lineWidth: 1))
    }
}

/// Compact one-line arg rendering for the approval card. Drops the noisy
/// `account=` (same on every card) and leads with the filter that matters.
private func argSummary(_ args: [String: String]) -> String {
    let order = ["from", "to", "subject", "subjectContains", "dest", "mailbox",
                 "olderThan", "before", "after", "status", "minSize", "maxSize", "hasAttachment"]
    let skip: Set<String> = ["account"]
    let keys = args.keys.filter { !skip.contains($0) }
        .sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
    return keys.map { k in
        switch k {
        case "olderThan": return "older \(args[k]!)d"
        case "mailbox":   return args[k]!
        default:          return "\(k) \(args[k]!)"
        }
    }.joined(separator: " · ")
}

// MARK: cockpit helpers

func toolIcon(_ id: String) -> String {
    switch id {
    case "mail.send":     return "paperplane.fill"
    case "mail.delete":   return "trash.fill"
    case "mail.draft":    return "square.and.pencil"
    case "mail.headers":  return "tray.full.fill"
    case "cal.add":       return "calendar.badge.plus"
    case "reminder.add":  return "checklist"
    case "note.add":      return "note.text"
    case "auto.rm":       return "clock.badge.xmark"
    default:              return "bolt.fill"
    }
}

func toolTint(_ id: String) -> Color {
    if id == "cal.add" { return .red }
    if id == "reminder.add" || id == "note.add" { return .purple }
    if id.hasPrefix("mail") { return .blue }
    if id.hasPrefix("auto") { return .teal }
    return .orange
}

func relativeTime(_ iso: String) -> String {
    let f = ISO8601DateFormatter()
    guard let d = f.date(from: iso) else { return "" }
    return relativeTime(d)
}

func relativeTime(_ d: Date) -> String {
    let rel = RelativeDateTimeFormatter()
    rel.unitsStyle = .abbreviated
    return rel.localizedString(for: d, relativeTo: Date())
}
