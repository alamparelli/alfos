import Foundation

/// Cleans the raw `content of message` that Mail.app hands back into something
/// an LLM (or human) can read without the noise: residual HTML, the quoted
/// reply tail, signatures, layout whitespace. Ported from the legacy
/// `MCPCompactBody.stripHTMLToText` (removed in the Phase 3 rip), that one
/// walked the raw RFC822 MIME tree; here Mail has already decoded the body, so
/// we only need the text-level cleanup + reply/signature trimming + a cap.
public enum MailBody {
    /// Generous cap, this is for *reading* a single message, not feeding a
    /// whole mailbox. Truncation is marked explicitly so a clipped body is
    /// never mistaken for the whole thing.
    public static let byteCap = 8 * 1024

    public static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if looksLikeHTML(s) { s = stripHTMLToText(s) } else { s = collapseWhitespace(s) }
        s = trimQuotedReply(s)
        s = trimSignature(s)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return cap(s)
    }

    // MARK: - HTML → text (legacy MCPCompactBody.stripHTMLToText)

    private static func looksLikeHTML(_ s: String) -> Bool {
        for tag in ["<div", "<p>", "<p ", "<table", "<html", "<br", "<span", "<td", "<a "] {
            if s.range(of: tag, options: .caseInsensitive) != nil { return true }
        }
        return false
    }

    public static func stripHTMLToText(_ html: String) -> String {
        var s = html
        s = removeBlocks(in: s, tag: "script")
        s = removeBlocks(in: s, tag: "style")
        s = removeBlocks(in: s, tag: "head")
        s = collapse(s, "<!--[\\s\\S]*?-->", "")
        let blockBreaks = ["</p>", "</div>", "</h1>", "</h2>", "</h3>",
                           "</h4>", "</h5>", "</h6>", "</li>", "<br>", "<br/>", "<br />"]
        for token in blockBreaks { s = s.replacingOccurrences(of: token, with: "\n", options: .caseInsensitive) }
        s = collapse(s, "<[^>]+>", "")
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
        ]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        for ch in ["\u{00A0}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}"] {
            s = s.replacingOccurrences(of: ch, with: " ")
        }
        return collapseWhitespace(s)
    }

    private static func collapseWhitespace(_ input: String) -> String {
        var s = input
        s = collapse(s, "[ \\t]+\\n", "\n")    // trailing spaces
        s = collapse(s, "(?m)^[ \\t]+", "")     // leading indentation
        s = collapse(s, "[ \\t]{2,}", " ")      // interior runs
        s = collapse(s, "\\n{3,}", "\n\n")      // 3+ blank lines
        return s
    }

    // MARK: - Reply / signature trimming

    /// Cut the quoted tail of a reply so only the new content remains. Looks
    /// for the common EN/FR client delimiters and the first run of `>` quotes.
    private static func trimQuotedReply(_ s: String) -> String {
        var cutAt = s.endIndex
        func consider(_ r: Range<String.Index>?) { if let r, r.lowerBound < cutAt { cutAt = r.lowerBound } }
        // Literal dividers.
        for marker in ["-----Original Message-----", "-----Message d'origine-----",
                       "________________________________"] {
            consider(s.range(of: marker))
        }
        // "On … wrote:" / "Le … a écrit :", line-anchored.
        for pat in ["(?m)^On .{0,200}? wrote:\\s*$",
                    "(?m)^Le .{0,200}?(a écrit|écrit)\\s*:\\s*$",
                    "(?m)^>.*$"] {
            if let re = try? NSRegularExpression(pattern: pat),
               let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let r = Range(m.range, in: s) {
                consider(r)
            }
        }
        return String(s[..<cutAt])
    }

    /// Drop the signature block introduced by the standard "-- " delimiter.
    private static func trimSignature(_ s: String) -> String {
        if let r = s.range(of: "\n-- \n") { return String(s[..<r.lowerBound]) }
        return s
    }

    // MARK: - Helpers (legacy)

    private static func cap(_ text: String) -> String {
        let utf8 = Array(text.utf8)
        guard utf8.count > byteCap else { return text }
        var cut = byteCap
        while cut > 0 && (utf8[cut] & 0xC0) == 0x80 { cut -= 1 }
        let head = String(decoding: utf8[..<cut], as: UTF8.self)
        return head + "\n\n[truncated: \(utf8.count - cut) more bytes]"
    }

    private static func collapse(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    private static func removeBlocks(in s: String, tag: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }
}
