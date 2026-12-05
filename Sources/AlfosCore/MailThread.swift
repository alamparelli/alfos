import Foundation

/// Formats the raw `mail.thread` AppleScript output into a compact, chronological
/// thread view (the one-call summary of a whole mail thread). The script emits a `total=<M>` header line then one line per
/// message: `<iso> || <from> || <message-id> || <snippet>`. Kept out of the
/// osascript-heavy HarnessTools so the parse/sort/dedupe logic stays testable and
/// HarnessTools keeps one responsibility (the tool + script registry).
public enum MailThread {

    private struct Msg {
        let iso: String
        let from: String
        let id: String
        let snippet: String
    }

    public static func format(_ raw: String) -> String {
        var lines = raw.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        var total = 0
        if let first = lines.first, first.hasPrefix("total=") {
            total = Int(first.dropFirst("total=".count).trimmingCharacters(in: .whitespaces)) ?? 0
            lines.removeFirst()
        }

        let msgs = lines.compactMap(parse).sorted { $0.iso < $1.iso }
        guard !msgs.isEmpty else { return "(no messages in that thread)" }

        let participants = orderedUnique(msgs.map { shortSender($0.from) })
        var header = "thread | \(total) message(s)"
        if msgs.count < total { header += " | showing oldest-first \(msgs.count)" }
        header += " | participants: \(participants.joined(separator: ", "))"

        let body = msgs.enumerated().map { i, m in
            "[\(i + 1)] \(m.iso) | \(m.from)\n    id: \(m.id)\n    \(m.snippet)"
        }.joined(separator: "\n\n")

        return header + "\n\n" + body
    }

    /// `<iso> || <from> || <message-id> || <snippet>`. The snippet is the LAST
    /// field, so a `||` inside the body text can't split it, rejoin the tail.
    private static func parse(_ line: String) -> Msg? {
        let parts = line.components(separatedBy: " || ")
        guard parts.count >= 4 else { return nil }
        return Msg(iso: parts[0], from: parts[1], id: parts[2],
                   snippet: parts[3...].joined(separator: " || "))
    }

    /// "Name <email>" -> "Name"; a bare address stays as-is.
    private static func shortSender(_ s: String) -> String {
        if let lt = s.firstIndex(of: "<") {
            let name = s[..<lt].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !name.isEmpty { return name }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func orderedUnique(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { seen.insert($0).inserted }
    }
}
