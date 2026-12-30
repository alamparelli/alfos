import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AlfosCore

// Settings → Automations: the EDITING surface for the looper engine (the
// popup tab is read-and-act only). Lists every automation with full controls,
// hosts the add/edit form, and exposes the engine configuration (the looper
// folder). All mutations go through the `looper` CLI via LooperEngine, the
// engine stays the single implementation, independent of policy/audit.

struct AutomationsPane: View {
    @ObservedObject var model: CockpitModel
    @State private var editorContext: EditorContext?
    @State private var pendingDelete: Automation?

    private struct EditorContext: Identifiable {
        let existing: Automation?
        var id: String { existing?.name ?? "new" }
    }

    var body: some View {
        Form {
            Section {
                if model.automations.isEmpty {
                    Text("No automations. Schedule an agent (a Claude Code prompt), a script (a shell command, no LLM) or a harness tool on a cadence - launchd runs them even when Alfos is closed.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.automations) { a in
                        SettingsAutomationRow(
                            a: a, model: model,
                            onEdit: { editorContext = EditorContext(existing: a) },
                            onDelete: { pendingDelete = a })
                    }
                }
                Button { editorContext = EditorContext(existing: nil) } label: {
                    Label("Add automation...", systemImage: "plus")
                }
            } header: {
                Text("Automations")
            } footer: {
                Text("Executed by the native engine (launchd) - independent of the cockpit, the policy and the approval queue. A \"tool\" automation re-enters the policy at run time, like any other agent call.")
            }

            Section {
                LabeledContent("Automations folder") {
                    Text(LooperEngine.automationsDir.path
                            .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([LooperEngine.automationsDir])
                    }
                }
                LabeledContent("Engine") {
                    Label("native (launchd) - alfos auto-run", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                        .lineLimit(1).truncationMode(.middle)
                }
                LabeledContent("Open live run in") {
                    Text(model.terminalApp.isEmpty ? "Terminal (default)" : terminalDisplayName(model.terminalApp))
                        .font(.callout)
                        .lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Terminal") { model.setTerminalApp("Terminal") }
                    Button("iTerm") { model.setTerminalApp("iTerm") }
                    Button("Choose...") { chooseTerminal() }
                    if !model.terminalApp.isEmpty {
                        Button("Use default") { model.setTerminalApp(nil) }
                    }
                }
            } header: {
                Text("Engine")
            } footer: {
                Text("Each automation is a folder in ~/alfos/automations - its loop.json (config), AGENT.md (instructions) and JOURNAL.md. The native engine (launchd → alfos auto-run) runs them independently of the cockpit; per-machine runtime lives in ~/alfos/.runtime. “Open live run in” is the terminal the cockpit opens for a running headless agent (tmux attach) - pick any terminal from /Applications.")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editorContext) { ctx in
            AutomationEditor(model: model, existing: ctx.existing)
        }
        .confirmationDialog(
            "Delete automation “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let a = pendingDelete { model.removeAutomation(a) }
                pendingDelete = nil
            }
        } message: {
            Text("Removes its launchd agent and its ~/alfos/automations folder (config, instructions, journal) + runtime state. The log file is kept.")
        }
    }

    /// Pick any terminal app from /Applications for the "Open live run" button.
    /// Stores the full `.app` path; `open -a <path>` accepts it.
    private func chooseTerminal() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose the terminal app to open a live run in (Terminal, iTerm, ...)"
        if panel.runModal() == .OK, let url = panel.url {
            model.setTerminalApp(url.path)
        }
    }

    /// Display just the app name for a stored value (path → basename, else as-is).
    private func terminalDisplayName(_ value: String) -> String {
        value.hasPrefix("/") ? (value as NSString).lastPathComponent
                                  .replacingOccurrences(of: ".app", with: "")
                             : value
    }
}

// MARK: - List row

private struct SettingsAutomationRow: View {
    let a: Automation
    @ObservedObject var model: CockpitModel
    var onEdit: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { a.enabled },
                                     set: { model.setAutomationEnabled(a, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(a.name).font(.callout.weight(.medium))
                    kindChip
                    if a.running {
                        Text("running...").font(.caption2).foregroundStyle(.teal)
                    }
                }
                Text("\(a.schedule.display) · \(a.workSummary)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if let outcome = a.lastOutcome, let when = a.lastRun {
                    Text(outcome == .ok      ? "last run ✓ \(relativeTime(when))"
                       : outcome == .stopped ? "last run ■ stopped \(relativeTime(when))"
                       : outcome == .offline ? "last run ◌ offline \(relativeTime(when))"
                       : "last run ✗ exit \(a.lastExit ?? -1) \(relativeTime(when))")
                        .font(.caption2)
                        .foregroundStyle(outcome == .failed ? Color.red : Color.secondary)
                }
            }
            Spacer()
            HStack(spacing: 2) {
                iconButton("play.fill", help: "Run now", disabled: a.running) { model.runAutomation(a) }
                iconButton("doc.text", help: "Open log") { model.openAutomationLog(a) }
                iconButton("folder", help: "Open folder") {
                    NSWorkspace.shared.open(LooperEngine.automationsDir.appendingPathComponent(a.name))
                }
                iconButton("pencil", help: "Edit") { onEdit() }
                iconButton("trash", help: "Delete") { onDelete() }
            }
        }
        .opacity(a.enabled ? 1 : 0.5)
    }

    private var kindChip: some View {
        Text(a.kind.rawValue)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(kindTint)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(kindTint.opacity(0.15)))
    }

    private var kindTint: Color {
        switch a.kind {
        case .agent:  return .purple
        case .script: return .secondary
        case .tool:   return Color.accentColor
        }
    }

    private func iconButton(_ symbol: String, help: String, disabled: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(disabled)
            .help(help)
    }
}

// MARK: - Editor

private struct AutomationEditor: View {
    @ObservedObject var model: CockpitModel
    let existing: Automation?
    @Environment(\.dismiss) private var dismiss

    @State private var kind: Automation.Kind = .agent
    @State private var name = ""
    // schedule
    private enum ScheduleType: String, CaseIterable, Identifiable {
        case interval = "Every", daily = "Daily at", weekly = "Weekly", hours = "At hours"
        var id: String { rawValue }
    }
    @State private var scheduleType: ScheduleType = .daily
    @State private var everyMinutes = 360
    @State private var dailyHour = 9
    @State private var dailyMinute = 0
    @State private var weekday = 1   // launchd Weekday: 1 = Monday
    @State private var hoursText = "8,12,16"
    // agent
    @State private var prompt = ""
    @State private var clientID = "claude"
    @State private var modelID = "sonnet"
    @State private var effort = ""
    @State private var visible = false
    @State private var screen = ""
    // script / tool
    @State private var command = ""
    @State private var toolID = ""
    @State private var toolArgs = ""
    @State private var notifyOnFail = false
    // common
    @State private var cwd = ""
    @State private var addDirs = ""
    @State private var unattendedBypass = false
    @State private var error: String?

    private var isNew: Bool { existing == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New automation" : "Edit “\(existing!.name)”")
                .font(.headline)
                .padding([.horizontal, .top])

            Form {
                Section {
                    if isNew {
                        Picker("Kind", selection: $kind) {
                            Text("Agent - LLM prompt (Claude / Codex / Antigravity / Grok / Vibe)").tag(Automation.Kind.agent)
                            Text("Script - shell command, no LLM").tag(Automation.Kind.script)
                            Text("Tool - harness tool via policy").tag(Automation.Kind.tool)
                        }
                        TextField("Name", text: $name, prompt: Text("my-automation"))
                    }
                }

                Section("Schedule") {
                    Picker("Repeats", selection: $scheduleType) {
                        ForEach(ScheduleType.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch scheduleType {
                    case .interval:
                        Stepper("Every \(everyMinutes) min", value: $everyMinutes, in: 5...1440, step: 5)
                    case .daily:
                        HStack {
                            Stepper("Hour: \(dailyHour)", value: $dailyHour, in: 0...23)
                            Stepper("Minute: \(String(format: "%02d", dailyMinute))", value: $dailyMinute, in: 0...59, step: 5)
                        }
                    case .weekly:
                        HStack {
                            Picker("Day", selection: $weekday) {
                                ForEach(0..<7, id: \.self) { Text(Automation.Schedule.weekdayName($0)).tag($0) }
                            }
                            .frame(width: 110)
                            Stepper("Hour: \(dailyHour)", value: $dailyHour, in: 0...23)
                            Stepper("Minute: \(String(format: "%02d", dailyMinute))", value: $dailyMinute, in: 0...59, step: 5)
                        }
                    case .hours:
                        TextField("Hours (comma list)", text: $hoursText, prompt: Text("8,12,16"))
                    }
                }

                switch kind {
                case .agent:
                    Section("Agent") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Prompt").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: $prompt)
                                .font(.callout)
                                .frame(height: 80)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                        }
                        // Client + model/effort are driven by the AgentClients
                        // catalog, adding a CLI there rebuilds this form.
                        Picker("Client", selection: $clientID) {
                            ForEach(AgentClients.all) {
                                Label($0.display, systemImage: AgentClientVisuals.icon($0.id)).tag($0.id)
                            }
                        }
                        .onChange(of: clientID) { _, new in
                            modelID = AgentClients.find(new).defaultModel ?? ""
                        }
                        clientFields(for: AgentClients.find(clientID))
                        Toggle("Allow the agent to run without permission prompts (unsafe)", isOn: $unattendedBypass)
                        Text("Disables the client's permission prompts and sandbox for this automation. Only enable it for automations you fully trust.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Visible iTerm2 window", isOn: $visible)
                        if visible {
                            TextField("Screen index (optional)", text: $screen)
                        }
                    }
                case .script:
                    Section("Script") {
                        TextField("Command", text: $command, prompt: Text("npm run deploy && ..."), axis: .vertical)
                            .lineLimit(2...4)
                            .font(.callout.monospaced())
                        Toggle("Email me on failure", isOn: $notifyOnFail)
                    }
                case .tool:
                    Section("Tool") {
                        TextField("Tool id", text: $toolID, prompt: Text("mail.notify"))
                            .font(.callout.monospaced())
                        TextField("Args (key=value ...)", text: $toolArgs, prompt: Text("subject=... body=..."))
                            .font(.callout.monospaced())
                        Toggle("Email me on failure", isOn: $notifyOnFail)
                    }
                }

                Section {
                    HStack {
                        TextField("Working directory", text: $cwd, prompt: Text("~ (default)"))
                            .font(.callout.monospaced())
                        Button("Browse...") { browseCwd() }
                    }
                    if kind == .agent && ["claude", "vibe"].contains(clientID) {
                        TextField("Extra directories", text: $addDirs, prompt: Text("~/Vault, ~/Dev/other (comma-separated)"))
                            .font(.callout.monospaced())
                        Text("Folders this agent may read and write without a permission prompt. Unattended runs auto-deny any other prompt.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let error {
                    Section {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(isNew ? "Add" : "Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .padding()
        }
        .frame(width: 480, height: 520)
        .onAppear { prefill() }
    }

    /// Model + effort rows, rendered from the selected client's descriptor.
    @ViewBuilder
    private func clientFields(for spec: AgentClient) -> some View {
        if spec.modelOptions.isEmpty {
            TextField("Model", text: $modelID, prompt: Text(spec.modelPlaceholder))
                .font(.callout.monospaced())
        } else {
            Picker("Model", selection: $modelID) {
                ForEach(spec.modelOptions, id: \.self) { Text($0).tag($0) }
            }
        }
        if spec.supportsEffort {
            Picker("Effort", selection: $effort) {
                Text("model default").tag("")
                ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
            }
        }
    }

    private var canSave: Bool {
        let nameOK = isNew ? name.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil : true
        let workOK: Bool
        switch kind {
        case .agent:  workOK = !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .script: workOK = !command.trimmingCharacters(in: .whitespaces).isEmpty
        case .tool:   workOK = !toolID.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return nameOK && workOK
    }

    private func prefill() {
        guard let a = existing else { return }
        kind = a.kind
        name = a.name
        switch a.schedule {
        case .interval(let m):        scheduleType = .interval; everyMinutes = m
        case .calendar(let h, let m): scheduleType = .daily; dailyHour = h; dailyMinute = m
        case .hours(let hs, _):       scheduleType = .hours; hoursText = hs.map(String.init).joined(separator: ",")
        case .weekly(let wd, let h, let m): scheduleType = .weekly; weekday = wd; dailyHour = h; dailyMinute = m
        }
        prompt = a.prompt ?? ""
        clientID = a.client
        modelID = a.model ?? "sonnet"
        effort = a.effort ?? ""
        visible = a.visible && a.kind == .agent
        screen = a.screen.map(String.init) ?? ""
        notifyOnFail = a.notifyOnFail
        cwd = a.cwd ?? ""
        addDirs = a.addDirs.joined(separator: ", ")
        unattendedBypass = a.unattendedBypass && a.kind == .agent
        switch a.kind {
        case .script:
            command = a.command ?? ""
        case .tool:
            // command is "<alfos path> run <tool> <args…>", split back for the form.
            let stripped = Automation.stripAlfosRunPrefix(a.command ?? "")
            let parts = stripped.split(separator: " ", maxSplits: 1)
            toolID = parts.first.map(String.init) ?? ""
            toolArgs = parts.count > 1 ? String(parts[1]) : ""
        case .agent:
            break
        }
    }

    private func save() {
        let schedule: Automation.Schedule
        switch scheduleType {
        case .interval:
            schedule = .interval(minutes: everyMinutes)
        case .daily:
            schedule = .calendar(hour: dailyHour, minute: dailyMinute)
        case .weekly:
            schedule = .weekly(weekday: weekday, hour: dailyHour, minute: dailyMinute)
        case .hours:
            guard let hs = Automation.Schedule.parseHours(hoursText) else {
                error = "Hours must be a comma list of 0-23 (e.g. 8,12,16)."
                return
            }
            schedule = .hours(hs, minute: 0)
        }

        let work: AutomationDraft.Work
        switch kind {
        case .agent:
            let spec = AgentClients.find(clientID)
            work = .agent(prompt: prompt,
                          model: modelID,
                          client: clientID,
                          effort: spec.supportsEffort && !effort.isEmpty ? effort : nil,
                          visible: visible,
                          screen: visible ? Int(screen) : nil)
        case .script:
            work = .script(command: command, notifyOnFail: notifyOnFail)
        case .tool:
            work = .tool(tool: toolID.trimmingCharacters(in: .whitespaces),
                         args: toolArgs, notifyOnFail: notifyOnFail)
        }

        let draft = AutomationDraft(name: isNew ? name : existing!.name,
                                    work: work, schedule: schedule,
                                    cwd: cwd.isEmpty ? nil : cwd,
                                    addDirs: AutomationDraft.parseDirs(addDirs),
                                    unattendedBypass: kind == .agent && unattendedBypass)
        do {
            try model.saveAutomation(draft, isNew: isNew)
            dismiss()
        } catch {
            self.error = "\(error)"
        }
    }

    private func browseCwd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            cwd = url.path
        }
    }
}
