import SwiftUI
import AppKit
import AlfosCore

// Automations tab of the menu-bar popup: a glanceable list of the looper
// engine's loops with one-click quick actions (run now / pause / log). The
// popup is read-and-act only, creating and editing happens in Settings →
// Automations, reached from the header gear.

struct AutomationsTabView: View {
    @ObservedObject var model: CockpitModel

    var body: some View {
        VStack(spacing: 0) {
            if model.automations.isEmpty {
                emptyState
            } else if model.automations.count <= 7 {
                rows
            } else {
                ScrollView { rows }
                    .frame(height: 420)
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 3) {
            ForEach(model.automations) { AutomationRow(a: $0, model: model) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.2.circlepath")
                .font(.system(size: 32))
                .foregroundStyle(.teal.gradient)
            Text("No automations").font(.callout.weight(.medium))
            Text("Schedule agents, scripts or tools -\nthey run via launchd, even with Alfos closed.")
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

// MARK: - Row

struct AutomationRow: View {
    let a: Automation
    @ObservedObject var model: CockpitModel
    @State private var hovering = false
    @State private var showingPreview = false

    var body: some View {
        HStack(spacing: 10) {
            kindBadge
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(a.name)
                        .font(.system(.callout, design: .rounded).weight(.medium))
                        .lineLimit(1)
                    if a.kind == .agent, let m = AgentClientVisuals.modelShort(a.model) {
                        Text(m)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(kindTint)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(kindTint.opacity(0.13)))
                            .lineLimit(1)
                    }
                    if !a.enabled {
                        Text("paused")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary.opacity(0.6)))
                    }
                }
                statusLine
            }
            Spacer(minLength: 6)
            if hovering { quickActions } else { statusGlyph }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.055) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { h in
            withAnimation(.easeOut(duration: 0.12)) { hovering = h }
        }
        .opacity(a.enabled ? 1 : 0.55)
        .help(a.previewText)
        .popover(isPresented: $showingPreview, arrowEdge: .leading) {
            PromptPreview(title: a.name, prompt: a.prompt ?? a.workSummary)
        }
    }

    // MARK: pieces

    private var kindBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(kindTint.gradient)
                .frame(width: 26, height: 26)
            Image(systemName: kindIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    // Agent rows take their identity from the CLI that runs them (claude/codex/
    // gemini); script/tool keep their kind glyph.
    private var kindIcon: String {
        switch a.kind {
        case .agent:  return AgentClientVisuals.icon(a.client)
        case .script: return "terminal.fill"
        case .tool:   return "bolt.fill"
        }
    }

    private var kindTint: Color {
        switch a.kind {
        case .agent:  return AgentClientVisuals.color(a.client)
        case .script: return Color(nsColor: .systemGray)
        case .tool:   return .orange
        }
    }

    private var statusLine: some View {
        HStack(spacing: 4) {
            Text(a.schedule.display)
            if a.running {
                Text("·")
                Text("running...").foregroundStyle(.teal)
            } else if let outcome = a.lastOutcome, let when = a.lastRun {
                Text("·")
                switch outcome {
                case .ok:
                    Text("✓ \(relativeTime(when))").foregroundStyle(.secondary)
                case .stopped:
                    Text("■ stopped \(relativeTime(when))").foregroundStyle(.secondary)
                case .offline:
                    Text("◌ offline \(relativeTime(when))").foregroundStyle(.secondary)
                case .failed:
                    Text("✗ exit \(a.lastExit ?? -1) \(relativeTime(when))").foregroundStyle(.red)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Resting state: one glyph that says how the loop is doing.
    @ViewBuilder private var statusGlyph: some View {
        if a.running {
            Image(systemName: "circle.dotted.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.teal)
                .symbolEffect(.pulse, options: .repeating)
        } else if let outcome = a.lastOutcome {
            switch outcome {
            case .ok:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(Color.green.opacity(0.75))
            case .stopped:
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            case .offline:
                Image(systemName: "wifi.slash")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }

    /// Hover state: the three quick actions. Everything else is Settings.
    private var quickActions: some View {
        HStack(spacing: 2) {
            // Attach to a LIVE headless run in a foreground Terminal (looper attach).
            // Only headless agent runs are tmux-hosted; visible ones already have a
            // window. Hidden for clients whose detached run renders nothing in the
            // pane (e.g. Antigravity's silent --print), nothing to watch.
            if a.running && a.kind == .agent && !a.visible
                && AgentClients.find(a.client).supportsLiveView {
                actionButton("macwindow", help: "Open live run in Terminal") {
                    model.attachAutomation(a)
                }
            }
            // Stop a CURRENTLY running run (≠ pause, which only affects scheduling).
            if a.running {
                actionButton("stop.fill", help: "Stop run", tint: .red) {
                    model.stopAutomation(a)
                }
            }
            actionButton("play.fill", help: "Run now", disabled: a.running) {
                model.runAutomation(a)
            }
            actionButton(a.enabled ? "pause.fill" : "play.circle", help: a.enabled ? "Pause" : "Resume") {
                model.setAutomationEnabled(a, !a.enabled)
            }
            if a.kind == .agent {
                actionButton("doc.text.magnifyingglass", help: "Preview prompt") {
                    showingPreview = true
                }
            }
            actionButton("doc.text", help: "Open log") {
                model.openAutomationLog(a)
            }
        }
    }

    private func actionButton(_ symbol: String, help: String, disabled: Bool = false,
                              tint: Color? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : (tint ?? .secondary))
        .disabled(disabled)
        .help(help)
    }
}
