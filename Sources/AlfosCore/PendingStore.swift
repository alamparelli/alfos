import Foundation

/// A generic action awaiting user approval. Deliberately NOT the IMAP-shaped
/// `ActionRecord` (uid/folder/SMTP), an OSAScript action is just a tool id +
/// its args. The CLI writes these; the menu-bar cockpit reads + resolves them.
public struct PendingAction: Codable, Identifiable, Sendable {
    public let id: String
    public let tool: String
    public let args: [String: String]
    public let summary: String
    public let createdAt: String
    /// Human-readable impact preview computed at queue time (e.g. "594
    /// message(s), 96.7 MB"). Shown on the approval card before approval.
    /// Optional → old pending files without it decode to nil.
    public let preview: String?

    public init(id: String, tool: String, args: [String: String], summary: String,
                createdAt: String, preview: String? = nil) {
        self.id = id
        self.tool = tool
        self.args = args
        self.summary = summary
        self.createdAt = createdAt
        self.preview = preview
    }

    /// Summary recomputed from `tool` + `args` (same formula as the enqueue
    /// path). The stored `summary` stays only for JSON backward compatibility
    /// and is never trusted for display.
    public var derivedSummary: String { PendingDigest.summary(toolID: tool, args: args) }

    /// Impact preview recomputed from `tool` + `args` through the tool's own
    /// read-only preview closure, so the human sees what the args really do.
    public var derivedPreview: String? { Tools.find(tool)?.preview?(args) }
}

/// File-backed queue under `<configDir>/pending/`. One JSON per action. Simple
/// on purpose: no schema migration, trivially shared between the CLI and the
/// (also non-sandboxed Developer ID) app, both default to the same
/// `~/Library/Application Support/alfos/`.
public struct PendingStore {
    public let dir: URL

    public init(configDir: URL) {
        self.dir = configDir.appendingPathComponent("pending", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Convenience: the default non-sandboxed config dir (matches `AlfosDB()`).
    public init() {
        self.init(configDir: ConfigDir.url)
    }

    public func add(_ a: PendingAction) throws {
        let data = try JSONEncoder().encode(a)
        try data.write(to: dir.appendingPathComponent("\(a.id).json"))
    }

    public func list() -> [PendingAction] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder()
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(PendingAction.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func get(_ id: String) -> PendingAction? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("\(id).json")) else { return nil }
        return try? JSONDecoder().decode(PendingAction.self, from: data)
    }

    public func remove(_ id: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).json"))
    }
}
