import SwiftUI

/// A lightweight, scrollable Markdown preview of an automation's prompt, shown in
/// a popover off the cockpit row so the operator can read WHAT an agent loop does
/// without the raw `#`/`**`/``` `` ``` noise of a plain tooltip. Renders headings,
/// bullets, fenced code blocks and inline emphasis; everything else is plain prose.
struct PromptPreview: View {
    let title: String
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
                Text(title).font(.system(.callout, design: .rounded).weight(.semibold)).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in b.view }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 380, height: 420)
    }

    // MARK: - Minimal block model

    private struct Block: Identifiable { let id = UUID(); let view: AnyView }

    private var blocks: [Block] {
        var out: [Block] = []
        var inCode = false
        var code: [String] = []

        func flushCode() {
            guard !code.isEmpty else { return }
            let text = code.joined(separator: "\n")
            out.append(Block(view: AnyView(
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
            )))
            code.removeAll()
        }

        for raw in prompt.components(separatedBy: "\n") {
            let line = raw
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode { flushCode() }
                inCode.toggle()
                continue
            }
            if inCode { code.append(line); continue }

            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                out.append(Block(view: AnyView(Spacer().frame(height: 2))))
            } else if t.hasPrefix("### ") {
                out.append(heading(String(t.dropFirst(4)), size: .subheadline))
            } else if t.hasPrefix("## ") {
                out.append(heading(String(t.dropFirst(3)), size: .callout))
            } else if t.hasPrefix("# ") {
                out.append(heading(String(t.dropFirst(2)), size: .headline))
            } else if let bullet = ["- ", "* ", "+ "].first(where: { t.hasPrefix($0) }) {
                out.append(Block(view: AnyView(
                    HStack(alignment: .top, spacing: 6) {
                        Text("•").foregroundStyle(.secondary)
                        inline(String(t.dropFirst(bullet.count)))
                    }
                )))
            } else {
                out.append(Block(view: AnyView(inline(t))))
            }
        }
        flushCode()
        return out
    }

    private func heading(_ s: String, size: Font) -> Block {
        Block(view: AnyView(
            inline(s).font(size.weight(.semibold)).padding(.top, 2)
        ))
    }

    /// Inline markdown (bold / italic / code / links). Falls back to plain text.
    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(a).font(.callout)
        }
        return Text(s).font(.callout)
    }
}
