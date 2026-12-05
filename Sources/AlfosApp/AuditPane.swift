import SwiftUI
import AppKit
import AlfosCore

/// The audit trail, every action Alfos runs, from any surface (cockpit, the
/// alfos CLI, the MCP shim), read through the shared `AuditLog` singleton.
struct AuditPane: View {
    // Loaded on appear (not at init), so opening another Settings tab never pays
    // for the audit query. Rows render lazily, see LazyVStack below.
    @State private var entries: [AuditEntry] = []
    @State private var total: Int = 0
    @State private var query = ""

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Audit log").font(.headline)
                    Text(searching
                         ? "\(entries.count) match\(entries.count == 1 ? "" : "es") · of \(total) recorded"
                         : "\(total) recorded · every action across the cockpit, CLI and MCP")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh", action: reload)
                Button("Purge >90d") { AuditLog.shared.purge(olderThanDays: 90); reload() }
            }
            .padding(12)

            // Search the WHOLE log (action / actor / outcome / reason / result),
            // not just the recent window.
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search the audit log...", text: $query)
                    .textFieldStyle(.plain)
                if searching {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12).padding(.bottom, 10)
            .onChange(of: query) { _, _ in reload() }

            Divider()

            if entries.isEmpty {
                Spacer()
                Text(searching ? "No matches for “\(query)”." : "No actions recorded yet.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                // LazyVStack: only the rows currently on screen are built, so a
                // long audit log (each row a DisclosureGroup) stays smooth.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                            AuditRow(entry: e)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                            Divider()
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        let q = query.trimmingCharacters(in: .whitespaces)
        entries = q.isEmpty ? AuditLog.shared.recent(limit: 200)
                            : AuditLog.shared.search(q, limit: 200)
        total = AuditLog.shared.count()
    }
}

private struct AuditRow: View {
    let entry: AuditEntry
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 5) {
                if let result = entry.details["result"], !result.isEmpty {
                    detailLine("Result", result, mono: true, emphasis: true)
                }
                if let impact = entry.details["impact"], !impact.isEmpty {
                    detailLine("Impact", impact, mono: true)
                }
                detailLine("Outcome", entry.outcome + (entry.reason.map { " · \($0)" } ?? ""))
                detailLine("When", entry.timestamp, mono: true)
                if let acc = entry.accountId, !acc.isEmpty { detailLine("Account", acc) }
                if !otherArgs.isEmpty {
                    Divider().padding(.vertical, 1)
                    ForEach(otherArgs, id: \.0) { k, v in detailLine(k, v, mono: true) }
                }
            }
            .padding(.top, 5).padding(.leading, 2)
        } label: {
            summary
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
        }
    }

    /// The call's arguments, minus the synthetic result/impact keys shown above.
    private var otherArgs: [(String, String)] {
        entry.details
            .filter { $0.key != "result" && $0.key != "impact" }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(tint).frame(width: 10)
            Text(entry.action).font(.callout.weight(.medium))
            Text(entry.actor)
                .font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
            Spacer()
            Text(entry.outcome).font(.caption2.weight(.medium)).foregroundStyle(tint)
            Text(shortTime).font(.caption2.monospaced()).foregroundStyle(.secondary)
        }
    }

    private func detailLine(_ key: String, _ value: String, mono: Bool = false, emphasis: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(mono ? .caption.monospaced() : .caption)
                .foregroundStyle(emphasis ? .primary : .secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// Green = it happened, red = error, orange = blocked/rejected, yellow = waiting.
    private var tint: Color {
        switch entry.outcome {
        case "executed", "approved", "auto_approved", "sent": return .green
        case "error":                                          return .red
        case "rejected", "denied":                             return Color.accentColor
        case "pending_approval", "needs_approval":             return .yellow
        default:                                               return .secondary
        }
    }

    /// "2026-06-04T06:03:21Z" → "06-04 06:03".
    private var shortTime: String {
        let t = entry.timestamp
        guard t.count >= 16 else { return t }
        let date = t.dropFirst(5).prefix(5)          // MM-dd
        let time = t.dropFirst(11).prefix(5)         // HH:mm
        return "\(date) \(time)"
    }
}
