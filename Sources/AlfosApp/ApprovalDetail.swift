import SwiftUI
import AppKit
import AlfosCore

// The approval DETAIL window. The menu-bar card stays deliberately compact (a
// short summary + a "Details" button); everything verbose, the full argument
// table, the impact preview, and the complete email body, is read here in a
// real resizable window that survives the popup closing, then approved or
// rejected in place. Keyed by the pending action's id (see AlfosAppEntry's
// `approval-detail` WindowGroup) so re-opening the same action focuses the
// window already on screen instead of stacking duplicates.

struct ApprovalDetailView: View {
    let pendingID: String
    @ObservedObject var model: CockpitModel
    @Environment(\.dismiss) private var dismiss
    @State private var rejecting = false
    @State private var reason = ""

    /// Resolve the live action from the model on every render: it may be
    /// approved or rejected elsewhere (the card, a notification) while this
    /// window is open, in which case we show the resolved state instead of a
    /// stale snapshot.
    private var action: PendingAction? { model.pending.first { $0.id == pendingID } }

    var body: some View {
        Group {
            if let p = action {
                detail(p)
            } else {
                resolvedState
            }
        }
        .frame(minWidth: 480, idealWidth: 580, minHeight: 380, idealHeight: 560)
    }

    // MARK: resolved / gone

    private var resolvedState: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 34)).foregroundStyle(.green.gradient)
            Text("Already handled").font(.callout.weight(.medium))
            Text("This action was approved or rejected elsewhere.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Close") { dismiss() }
                .buttonStyle(.bordered).controlSize(.small).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: full detail

    private func detail(_ p: PendingAction) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(p)
                    if let preview = p.derivedPreview { impactBanner(preview) }
                    if !detailRows(p.args).isEmpty { argsTable(p) }
                    if p.args["body"] != nil { emailBlock(p) }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            actionBar(p)
        }
    }

    private func header(_ p: PendingAction) -> some View {
        HStack(spacing: 10) {
            Image(systemName: toolIcon(p.tool))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(toolTint(p.tool).gradient))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.tool).font(.system(.title3, design: .rounded).weight(.semibold))
                    if p.tool.contains("delete") || p.tool.contains("send") {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text("Queued \(relativeTime(p.createdAt))")
                    .font(.caption).foregroundStyle(.secondary)
                Text(p.derivedSummary)
                    .font(.caption2).foregroundStyle(.tertiary)
                    .lineLimit(2).truncationMode(.tail)
            }
            Spacer()
            // Compose actions carry a recipient, offer opening the real thing
            // in Mail before approving (approving a send fires it immediately).
            if p.args["to"] != nil, p.args["body"] != nil {
                Button { openInMail(p) } label: {
                    Label("Open in Mail", systemImage: "arrow.up.forward.app").font(.caption)
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    private func impactBanner(_ preview: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").font(.caption)
            Text(preview).font(.callout.weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.orange)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.10)))
    }

    /// The full argument set as an aligned, selectable key/value table, the
    /// card only shows a truncated one-liner; here nothing is cut.
    private func argsTable(_ p: PendingAction) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(detailRows(p.args).enumerated()), id: \.offset) { i, row in
                HStack(alignment: .top, spacing: 12) {
                    Text(row.0)
                        .font(.caption.weight(.semibold).monospaced())
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    Text(row.1)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 7).padding(.horizontal, 10)
                .background(i.isMultiple(of: 2) ? Color.primary.opacity(0.03) : .clear)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary, lineWidth: 1))
    }

    private func emailBlock(_ p: PendingAction) -> some View {
        // Replies carry no `to`/`subject` arg (Mail derives them), show the
        // sender we're replying to + a synthesized Re: line instead.
        let isReply = p.tool.hasPrefix("mail.reply")
        return VStack(alignment: .leading, spacing: 6) {
            Text("Message").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            EmailPreview(
                tint: toolTint(p.tool),
                to: p.args["to"] ?? (isReply ? (p.args["from"] ?? "(original sender)") : ""),
                subject: p.args["subject"] ?? (isReply ? "Re: \(p.args["subjectContains"] ?? "")" : ""),
                bodyText: p.args["body"] ?? "")
        }
    }

    // MARK: action bar

    private func actionBar(_ p: PendingAction) -> some View {
        VStack(spacing: 8) {
            if rejecting {
                TextField("Reason (optional)", text: $reason)
                    .textFieldStyle(.roundedBorder).font(.callout)
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        model.reject(p, reason: reason); dismiss()
                    } label: {
                        Label("Confirm reject", systemImage: "xmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    Button("Cancel") { rejecting = false; reason = "" }
                        .buttonStyle(.bordered)
                }
            } else {
                HStack(spacing: 10) {
                    Button { model.approve(p); dismiss() } label: {
                        Label("Approve", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.green)
                    Button { rejecting = true } label: {
                        Label("Reject", systemImage: "xmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).tint(.red)
                }
            }
        }
        .controlSize(.large)
        .padding(14)
    }

    // MARK: helpers

    /// Full, ordered key/value rows, everything except the message body (shown
    /// on its own in `emailBlock`). Known keys lead in a sensible reading order;
    /// unknown ones fall to the end.
    private func detailRows(_ args: [String: String]) -> [(String, String)] {
        let order = ["from", "to", "subject", "subjectContains", "dest", "mailbox",
                     "account", "olderThan", "before", "after", "status",
                     "minSize", "maxSize", "hasAttachment"]
        let skip: Set<String> = ["body"]
        return args.keys.filter { !skip.contains($0) }
            .sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
            .map { ($0, args[$0]!) }
    }

    /// Opens the queued message in Mail.app's composer via a `mailto:` URL so the
    /// human can read/edit/send the real thing with their signature + threading.
    private func openInMail(_ p: PendingAction) {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = p.args["to"] ?? ""
        var items: [URLQueryItem] = []
        if let subject = p.args["subject"], !subject.isEmpty { items.append(.init(name: "subject", value: subject)) }
        if let body = p.args["body"], !body.isEmpty { items.append(.init(name: "body", value: body)) }
        comps.queryItems = items.isEmpty ? nil : items
        guard let url = comps.url else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Mini email render shared by the approval detail window, a tinted header
/// (recipient + subject) over a selectable body on an email-like canvas, so
/// reviewing a queued send/draft reads like reading the actual message.
struct EmailPreview: View {
    let tint: Color
    let to: String
    let subject: String
    let bodyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "envelope.fill").font(.system(size: 9)).foregroundStyle(tint)
                    Text("To").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    Text(to).font(.caption2.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                if !subject.isEmpty {
                    Text(subject).font(.caption.weight(.semibold)).lineLimit(3)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.10))

            if !bodyText.isEmpty {
                Divider()
                Text(bodyText)
                    .font(.callout).lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary, lineWidth: 1))
    }
}
