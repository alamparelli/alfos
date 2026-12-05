import SwiftUI
import AppKit
import AlfosCore

struct PolicyPane: View {
    @ObservedObject var model: CockpitModel
    @State private var showingEditor = false

    var body: some View {
        Form {
            Section {
                AutonomySlider(mode: Binding(get: { model.autonomyMode },
                                             set: { model.setAutonomy($0) }))
                    .frame(height: 22)
                    .padding(.top, 2)

                // Tick labels under the slider stops: leading / center / trailing
                // so they sit under the 0% / 50% / 100% tick marks.
                HStack(spacing: 0) {
                    ForEach(Array(AutonomyMode.allCases.enumerated()), id: \.element) { i, m in
                        Text(m.displayName)
                            .frame(maxWidth: .infinity,
                                   alignment: i == 0 ? .leading : (i == 2 ? .trailing : .center))
                            .fontWeight(m == model.autonomyMode ? .bold : .regular)
                            .foregroundStyle(m == model.autonomyMode ? m.tint : Color.secondary)
                    }
                }
                .font(.body)

                // Explanation of the currently-selected mode (the slider already
                // names it, so no redundant title here).
                HStack(spacing: 10) {
                    Image(systemName: model.autonomyMode.symbol)
                        .font(.title3)
                        .foregroundStyle(model.autonomyMode.tint)
                        .frame(width: 26)
                    Text(model.autonomyMode.blurb)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            } header: {
                Text("Autonomy")
            } footer: {
                Text("Raising autonomy (Guarded, YOLO) is human-only - agents (CLI and MCP) can only lower it. A deny rule will still block an action at any level (coming next).")
            }

            Section {
                EffectRow(title: "Reads", detail: "list, search, audit...",
                          effect: .read, mode: model.autonomyMode)
                EffectRow(title: "Creations", detail: "draft, reminder, event, note, contact",
                          effect: .create, mode: model.autonomyMode)
                EffectRow(title: "Destructive", detail: "send, delete, move, archive, flag, junk",
                          effect: .destructive, mode: model.autonomyMode)
            } header: {
                Text("What runs without asking")
            }

            Section {
                if model.rules.isEmpty {
                    Text("No rules yet - the slider decides every action.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.rules) { RuleRow(rule: $0, model: model) }
                }
                Button { showingEditor = true } label: {
                    Label("Add rule...", systemImage: "plus")
                }
            } header: {
                Text("Rules")
            } footer: {
                Text("Deny always wins, at every level (even YOLO). Allow lets matching actions run unattended in Guarded. The most specific rule applies.")
            }

            Section {
                LabeledContent("Pending approvals", value: "\(model.pendingCount)")
            } header: {
                Text("Queue")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingEditor) { RuleEditor(model: model) }
    }
}

/// One rule in the Policy pane list: enable toggle · decision badge · target ·
/// delete. The cockpit is the human surface, so any decision (incl. allow) and
/// any edit is permitted here.
private struct RuleRow: View {
    let rule: PolicyRule
    @ObservedObject var model: CockpitModel

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { rule.enabled }, set: { model.setRuleEnabled(rule, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            DecisionBadge(decision: rule.decision)
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.toolPattern + (rule.account.map { " · @\($0)" } ?? ""))
                    .font(.callout)
                if !rule.match.isEmpty {
                    Text(rule.match.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "   "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(role: .destructive) { model.removeRule(rule) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
        .opacity(rule.enabled ? 1 : 0.45)
    }
}

/// Shared allow/deny/ask pill used by both rule rows and proposal rows.
private struct DecisionBadge: View {
    let decision: PolicyRule.Decision
    var body: some View {
        let (txt, color): (String, Color) = {
            switch decision {
            case .allow: return ("allow", .green)
            case .deny:  return ("deny", .red)
            case .ask:   return ("ask", Color.accentColor)
            }
        }()
        Text(txt)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}

/// Sheet to create a rule. The human may pick any decision, including `allow`,
/// which the agent (CLI/MCP) can never grant itself.
private struct RuleEditor: View {
    @ObservedObject var model: CockpitModel
    @Environment(\.dismiss) private var dismiss

    @State private var decision: PolicyRule.Decision = .allow
    @State private var toolPattern = ""
    @State private var account = ""
    @State private var from = ""
    @State private var subjectContains = ""

    private var canSave: Bool { !toolPattern.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New rule").font(.headline).padding([.horizontal, .top])
            Form {
                Picker("Decision", selection: $decision) {
                    Text("Allow").tag(PolicyRule.Decision.allow)
                    Text("Ask").tag(PolicyRule.Decision.ask)
                    Text("Deny").tag(PolicyRule.Decision.deny)
                }
                .pickerStyle(.segmented)

                TextField("Tool - e.g. mail.archive or mail.*", text: $toolPattern)
                TextField("Account (optional)", text: $account)

                Section {
                    TextField("From contains", text: $from)
                    TextField("Subject contains", text: $subjectContains)
                } header: {
                    Text("Match (optional)")
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .padding()
        }
        .frame(width: 440)
    }

    private func save() {
        var match: [String: String] = [:]
        let f = from.trimmingCharacters(in: .whitespaces); if !f.isEmpty { match["from"] = f }
        let s = subjectContains.trimmingCharacters(in: .whitespaces); if !s.isEmpty { match["subjectContains"] = s }
        let acc = account.trimmingCharacters(in: .whitespaces)
        model.addRule(PolicyRule(account: acc.isEmpty ? nil : acc,
                                 toolPattern: toolPattern.trimmingCharacters(in: .whitespaces),
                                 match: match, decision: decision, source: .user))
        dismiss()
    }
}

/// One row of the live legend: shows whether this effect class auto-runs or
/// waits in the current mode. Drives off the SAME `ActionPolicy` the runner
/// uses, so the panel can never drift from real behaviour.
private struct EffectRow: View {
    let title: String
    let detail: String
    let effect: Effect
    let mode: AutonomyMode

    var body: some View {
        let asks = ActionPolicy.evaluate(effect: effect, mode: mode) == .ask
        LabeledContent {
            Text(asks ? "Asks" : "Auto")
                .font(.caption.weight(.semibold))
                .foregroundStyle(asks ? Color.accentColor : .green)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// SwiftUI presentation for the autonomy modes, kept in the app layer so
/// `AlfosCore` stays free of UI (Color / SF Symbol) assumptions. Internal:
/// the cockpit popup header colors the mode name with the same tint.
extension AutonomyMode {
    var symbol: String {
        switch self {
        case .panic:    return "lock.fill"
        case .guarded: return "person.2.fill"
        case .yolo:     return "bolt.fill"
        }
    }
    var tint: Color {
        switch self {
        case .panic:    return .red
        case .guarded: return .green
        case .yolo:     return Color.accentColor
        }
    }
}

/// AppKit `NSSlider` as a 3-stop autonomy slider: tick marks at Panic/Guarded/
/// YOLO, snap-to-tick (`allowsTickMarkValuesOnly`), and commit on mouse-up
/// (`isContinuous = false`) so each move is a single audited `setAutonomy`.
/// More faithful to the "slider, ramp of trust" intent than a segmented control.
struct AutonomySlider: NSViewRepresentable {
    @Binding var mode: AutonomyMode
    private let modes: [AutonomyMode] = [.panic, .guarded, .yolo]

    func makeNSView(context: Context) -> NSSlider {
        let s = NSSlider(value: Double(mode.rank), minValue: 0, maxValue: 2,
                         target: context.coordinator,
                         action: #selector(Coordinator.changed(_:)))
        s.numberOfTickMarks = 3
        s.allowsTickMarkValuesOnly = true
        s.tickMarkPosition = .below
        s.isContinuous = false
        s.controlSize = .large
        return s
    }

    func updateNSView(_ s: NSSlider, context: Context) {
        context.coordinator.parent = self
        if Int(s.doubleValue.rounded()) != mode.rank { s.doubleValue = Double(mode.rank) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        var parent: AutonomySlider
        init(parent: AutonomySlider) { self.parent = parent }
        @objc func changed(_ sender: NSSlider) {
            let i = max(0, min(2, Int(sender.doubleValue.rounded())))
            let picked = parent.modes[i]
            if picked != parent.mode { parent.mode = picked }
        }
    }
}
