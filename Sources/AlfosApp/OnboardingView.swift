import SwiftUI
import AppKit
import AlfosCore

/// First-run / replayable setup guide. Launchable today from Settings → General
/// ("Open the setup guide"); a dedicated `Window("onboarding")` scene hosts it
/// (a menu-bar accessory app has no main window). It walks a fresh install
/// through the three things it actually needs: granting app access, picking an
/// autonomy posture, and connecting an agent.
///
/// It reuses the REAL Settings building blocks (PermissionsSection, the audited
/// AutonomySlider, MCPSetup) rather than reimplementing them, so the guide can
/// never drift from the controls it stands in for. Firing it automatically on
/// first launch is a follow-up: a `UserDefaults` sentinel is already written on
/// finish (see `OnboardingState`).
struct OnboardingView: View {
    @ObservedObject var model: CockpitModel
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .welcome
    @State private var forward = true

    enum Step: Int, CaseIterable {
        case welcome, access, autonomy, connect, automate, done
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            stepContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal:   .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                .clipped()
            Divider()
            footer
        }
        .frame(width: 640, height: 580)
        .tint(.accentColor)
    }

    // MARK: Chrome

    private var header: some View {
        VStack(spacing: 11) {
            HStack(spacing: 9) {
                BrandMark(size: 20)
                Text("Set up Alfos").font(.headline)
                Spacer()
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            StepProgress(current: step.rawValue, total: Step.allCases.count)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var stepContent: some View {
        switch step {
        case .welcome:  WelcomeStep()
        case .access:   AccessStep()
        case .autonomy: AutonomyStep(model: model)
        case .connect:  ConnectStep()
        case .automate: AutomateStep()
        case .done:     DoneStep()
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") { goBack() }
                    .buttonStyle(.bordered)
            }
            Spacer()
            Button(primaryTitle) { primaryAction() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: return "Get started"
        case .done:    return "Finish"
        default:       return "Continue"
        }
    }

    // MARK: Navigation

    private func primaryAction() {
        if step == .done { finish() } else { goNext() }
    }

    private func goNext() {
        if let next = Step(rawValue: step.rawValue + 1) {
            forward = true
            withAnimation(.snappy) { step = next }
        }
    }

    private func goBack() {
        if let prev = Step(rawValue: step.rawValue - 1) {
            forward = false
            withAnimation(.snappy) { step = prev }
        }
    }

    private func finish() {
        OnboardingState.markCompleted()
        dismiss()
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    private let points: [(icon: String, text: String)] = [
        ("square.grid.2x2.fill", "It works in your real apps: Mail, Calendar, Messages, Notes, Reminders, Contacts, Finder."),
        ("hand.raised.fill", "You stay in charge. Anything it cannot undo waits for your approval first."),
        ("lock.fill", "It stays on your Mac. Every action is written to an audit log only you see."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    BrandMark(size: 64)
                        .background(Circle().fill(Color.accentColor.opacity(0.10))
                            .frame(width: 92, height: 92).blur(radius: 8))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Welcome to Alfos").font(.title.weight(.semibold))
                        Text("The auditable agent for your Mac")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }

                Text("Alfos lets the AI agent you already use (Claude Code, Codex or Grok) actually do things in your Mac apps: read your mail, draft replies, file reminders, tidy your inbox on a schedule. This quick guide gets it set up - about two minutes.")
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(points, id: \.icon) { p in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: p.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 30, height: 30)
                                .background(Color.accentColor.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 8))
                            Text(p.text).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 5)
                        }
                    }
                }
                .padding(.top, 2)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AccessStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Grant access to your apps").font(.title2.weight(.semibold))
                Text("macOS asks permission the first time Alfos touches each app. If that happens during a scheduled run while you are away, there is no one to approve it and the action is skipped. Granting them now, in one pass, means nothing gets blocked later. You only do this once.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            .padding(.bottom, 6)

            // Reuses the real Settings control, including its live status + the
            // disclaimed `alfos` bootstrap that keys grants to the autonomous identity.
            Form { PermissionsSection(showsCaption: false) }
                .formStyle(.grouped)
        }
    }
}

private struct AutonomyStep: View {
    @ObservedObject var model: CockpitModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose how much it does on its own").font(.title2.weight(.semibold))
                    Text("This sets the default posture. You can move it any time, and a single rule can always override it.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                AutonomySlider(mode: Binding(get: { model.autonomyMode },
                                             set: { model.setAutonomy($0) }))
                    .frame(height: 24)

                HStack(spacing: 0) {
                    ForEach(Array(AutonomyMode.allCases.enumerated()), id: \.element) { i, m in
                        Text(m.displayName)
                            .frame(maxWidth: .infinity,
                                   alignment: i == 0 ? .leading : (i == 2 ? .trailing : .center))
                            .fontWeight(m == model.autonomyMode ? .bold : .regular)
                            .foregroundStyle(m == model.autonomyMode ? m.tint : Color.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Image(systemName: model.autonomyMode.symbol)
                        .font(.title3).foregroundStyle(model.autonomyMode.tint).frame(width: 26)
                    Text(model.autonomyMode.blurb)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(model.autonomyMode.tint.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10))

                VStack(spacing: 6) {
                    EffectLegendRow(title: "Reads (list, search, audit)",
                                    effect: .read, mode: model.autonomyMode)
                    Divider()
                    EffectLegendRow(title: "Creations (draft, reminder, event)",
                                    effect: .create, mode: model.autonomyMode)
                    Divider()
                    EffectLegendRow(title: "Destructive (send, delete, move)",
                                    effect: .destructive, mode: model.autonomyMode)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ConnectStep: View {
    @StateObject private var model = MCPConnectModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect your agent").font(.title2.weight(.semibold))
                    Text("Alfos works with the agent you already run. Add the one(s) you use - one click writes the MCP server into its config. You can also do this later from Settings → Connect. Every client routes through the same approval queue and audit log.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                card {
                    ForEach(Array(MCPClients.all.enumerated()), id: \.element.id) { index, client in
                        if index > 0 { Divider() }
                        MCPClientRow(client: client, model: model)
                    }
                }

                Button("Copy MCP config snippet") {
                    guard let path = model.shimPath else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MCPSetup.snippet(path: path), forType: .string)
                    model.status = "Config copied - paste into any other stdio MCP client (e.g. Cursor)."
                }
                .buttonStyle(.bordered)
                .disabled(model.shimPath == nil)

                Text("The ChatGPT and Gemini desktop apps only take remote HTTP connectors, so they can't run alfos-mcp - use their CLI above.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let status = model.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.refresh() }
    }

    @ViewBuilder private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct AutomateStep: View {
    @State private var copied = false

    // A ready-to-paste instruction for the agent connected in the previous step.
    // Stays within the "Observe & Triage" tools: read + mail.archive + mail.flag.
    // Uses the explicit verb "archive" so the agent doesn't reach for
    // mail.move/reply/send, which would stop at the approval queue.
    private let prompt = """
    Set up an Alfos automation called "morning-triage" that runs every weekday at 8am. \
    On each run: read my unread mail from the last 24 hours, archive the newsletters \
    and receipts, and flag anything that looks urgent or needs a personal reply, so my \
    inbox is already triaged by the time I sit down.
    """

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Let it run on a schedule").font(.title2.weight(.semibold))
                    Text("An automation is your agent on a timer: it runs even while Alfos is closed and you're away, a Mac mini in the corner doing your morning triage or a weekly cleanup. Every run still goes through the same approval queue and audit log.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("The easiest way to make one is to ask the agent you just connected. Paste this to it:")
                    .fixedSize(horizontal: false, vertical: true)

                Text(prompt)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy prompt",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)

                Text("The agent creates the automation, its schedule and its prompt for you. Pause, edit or remove it any time in Settings → Automations.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DoneStep: View {
    private let recap: [String] = [
        "Tell your agent what to do, in plain language.",
        "Or schedule it from Settings → Automations to run on its own.",
        "Approvals and the audit log live in the menu bar, under the Alfos icon.",
    ]

    // Light, non-blocking nudge, no activation step here.
    private let ossNote = "Alfos is free and open source. Every irreversible action still waits for your approval."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 34)).foregroundStyle(.green)
                    Text("You're set.").font(.title.weight(.semibold))
                }

                Text("Alfos is ready. Here is what to do next:")
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(recap.enumerated()), id: \.offset) { index, r in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(index + 1)")
                                .font(.caption.weight(.bold)).foregroundStyle(.tint)
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                            Text(r).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 2)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "key.fill")
                        .font(.caption).foregroundStyle(.tint).frame(width: 22)
                        .padding(.top, 1)
                    Text(ossNote)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Shared pieces

/// Capsule progress track for the onboarding header: completed and current steps
/// fill with the accent tint, the current one widens, future steps stay faint.
private struct StepProgress: View {
    let current: Int
    let total: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                Capsule()
                    .fill(i <= current ? Color.accentColor : Color.secondary.opacity(0.2))
                    .frame(width: i == current ? 22 : 7, height: 5)
            }
        }
        .animation(.snappy, value: current)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Alfos "auditable eye" at a glance: iris rings around an amber pupil.
/// A tiny echo of the menu-bar status icon / website watermark, drawn cheaply.
private struct BrandMark: View {
    var size: CGFloat = 76
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: max(1, size / 38))
                .frame(width: size, height: size)
            Circle().stroke(Color.secondary.opacity(0.16), lineWidth: max(0.75, size / 76))
                .frame(width: size * 0.68, height: size * 0.68)
            Circle().fill(Color.accentColor).frame(width: size * 0.34, height: size * 0.34)
            Circle().fill(.white.opacity(0.85)).frame(width: size * 0.092, height: size * 0.092)
                .offset(x: -size * 0.066, y: -size * 0.066)
        }
        .frame(width: size, height: size)
    }
}

/// One row of the live autonomy legend, driven off the SAME `ActionPolicy` the
/// runner uses, so it can never claim behaviour the harness won't honour.
private struct EffectLegendRow: View {
    let title: String
    let effect: Effect
    let mode: AutonomyMode

    var body: some View {
        let asks = ActionPolicy.evaluate(effect: effect, mode: mode) == .ask
        HStack {
            Text(title).font(.callout)
            Spacer()
            Text(asks ? "Asks first" : "Runs on its own")
                .font(.caption.weight(.semibold))
                .foregroundStyle(asks ? Color.accentColor : .green)
        }
        .padding(.vertical, 3)
    }
}

/// First-run sentinel. The guide is launchable from Settings today; wiring it to
/// auto-present on first launch (from `AppDelegate`) just needs to read `completed`.
enum OnboardingState {
    private static let key = "alfos.onboarding.completed"
    static var completed: Bool { UserDefaults.standard.bool(forKey: key) }
    static func markCompleted() { UserDefaults.standard.set(true, forKey: key) }
    #if DEBUG
    /// Dev-only: clears the sentinel so the guide re-presents like a fresh install.
    static func reset() { UserDefaults.standard.set(false, forKey: key) }
    #endif
}
