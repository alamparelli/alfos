import SwiftUI
import AlfosCore

/// Visual identity for the agent CLIs (claude / codex / agy), the single place
/// the cockpit automation row badge AND the Settings client picker read, so an
/// agent automation's icon reflects WHICH engine runs it, and a chip shows its
/// model. Non-agent kinds (script / tool) keep their own kind glyph; this is
/// agent-only. Mirrors the `AgentClients` catalog (AlfosCore) on the visual side.
enum AgentClientVisuals {
    /// SF Symbol for a client id. Unknown ids fall back to the generic agent glyph.
    static func icon(_ clientID: String) -> String {
        switch clientID {
        case "claude": return "sparkles"
        case "codex":  return "chevron.left.forwardslash.chevron.right"
        case "agy":    return "circle.hexagongrid.fill"
        case "grok":   return "bolt.fill"
        case "vibe":   return "wind"
        default:       return "sparkles"
        }
    }

    /// Brand-ish tint per client (clay / green / blue), distinct at a glance.
    static func color(_ clientID: String) -> Color {
        switch clientID {
        case "claude": return Color(red: 0.82, green: 0.46, blue: 0.27)   // Anthropic clay
        case "codex":  return Color(red: 0.06, green: 0.64, blue: 0.52)   // OpenAI green
        case "agy":    return Color(red: 0.45, green: 0.35, blue: 0.95)   // Antigravity indigo
        case "grok":   return Color(red: 0.20, green: 0.22, blue: 0.26)   // xAI slate
        case "vibe":   return Color(red: 0.98, green: 0.31, blue: 0.06)   // Mistral orange
        default:       return .purple
        }
    }

    /// Short model label for the row chip, drops the redundant client prefix.
    /// e.g. "claude-opus-4-8" → "opus-4-8", "gemini-2.5-pro" → "2.5-pro",
    /// "gpt-5-codex" → "gpt-5-codex". nil when no model is pinned (client default).
    static func modelShort(_ model: String?) -> String? {
        guard let m = model?.trimmingCharacters(in: .whitespaces), !m.isEmpty else { return nil }
        for p in ["claude-", "gemini-"] where m.hasPrefix(p) { return String(m.dropFirst(p.count)) }
        return m
    }
}
