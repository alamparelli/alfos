import SwiftUI
import AlfosCore

/// Settings → Help. Renders the bundled human guide (`AlfosGuides.user`), the
/// same single source of truth the `how_it_works` MCP tool serves to the LLM,
/// but the user-facing one. Kept out of SettingsWindow.swift (already large) and
/// picked up via the synchronized folder group.
struct HelpPane: View {
    var body: some View {
        ScrollView {
            MarkdownText(AlfosGuides.user)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Minimal block-level Markdown renderer, enough for our guides (#/## headings,
/// `-` bullets, `|` table rows shown as plain rows, paragraphs with inline
/// emphasis/code). Avoids a dependency; inline styling comes free from
/// SwiftUI's `LocalizedStringKey` Markdown parsing.
private struct MarkdownText: View {
    let source: String
    init(_ source: String) { self.source = source }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                block.view
            }
        }
    }

    private enum Block {
        case h1(String), h2(String), bullet(String), paragraph(String)

        @ViewBuilder var view: some View {
            switch self {
            case .h1(let t):
                Text(t).font(.title2.weight(.bold)).padding(.top, 6)
            case .h2(let t):
                Text(t).font(.headline).padding(.top, 8)
            case .bullet(let t):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(.init(t))
                }
            case .paragraph(let t):
                Text(.init(t)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
        }
        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("## ") { flush(); out.append(.h2(String(line.dropFirst(3)))) }
            else if line.hasPrefix("# ") { flush(); out.append(.h1(String(line.dropFirst(2)))) }
            else if line.hasPrefix("- ") { flush(); out.append(.bullet(String(line.dropFirst(2)))) }
            else { para.append(line) }
        }
        flush()
        return out
    }
}
