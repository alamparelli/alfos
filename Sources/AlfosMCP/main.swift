import Foundation
import AlfosCore

// alfos-mcp, the thin MCP shim.
//
// Exposes the SAME AlfosCore Tools as the `alfos` CLI over the MCP stdio
// transport (newline-delimited JSON-RPC 2.0), so GUI agents (Claude Desktop,
// ChatGPT, Gemini) reach the harness the only way they can, MCP. Every call is
// routed through HarnessRunner: same YOLO gate, same approval queue, same audit
// trail, same actor-tagged journal ("mcp"). The shim adds zero capability the
// CLI doesn't already have, it's a transport, not a second brain.
//
// stdout carries protocol frames ONLY. Diagnostics go to stderr.

let SERVER_NAME = "alfos"
// Release builds carry the app version in the shim's Info.plist; the fallback covers bare swift build binaries.
let SERVER_VERSION = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.4.0"
let DEFAULT_PROTOCOL = "2025-06-18"

/// MCP / Anthropic tool names must match [A-Za-z0-9_-]; our ids use dots
/// (`mail.headers`). Map dot→underscore for the wire, reverse on call. No tool
/// id contains an underscore, so the mapping is lossless.
func mcpName(_ id: String) -> String { id.replacingOccurrences(of: ".", with: "_") }
let toolsByMCPName: [String: Tool] = Dictionary(
    uniqueKeysWithValues: Tools.all.map { (mcpName($0.id), $0) }
)

/// Shared data dir, same default the cockpit + CLI use, so approvals queued
/// here surface in the menu-bar cockpit. Overridable for tests.
let configDir: URL = {
    if let p = ProcessInfo.processInfo.environment["ALFOS_CONFIG_DIR"], !p.isEmpty {
        return URL(fileURLWithPath: p)
    }
    return ConfigDir.url
}()

func logErr(_ s: String) { FileHandle.standardError.write(Data("alfos-mcp: \(s)\n".utf8)) }

let stdout = FileHandle.standardOutput
func send(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: []) else { return }
    stdout.write(data)
    stdout.write(Data([0x0a]))
}
func reply(id: Any, result: [String: Any]) {
    send(["jsonrpc": "2.0", "id": id, "result": result])
}
func replyError(id: Any, code: Int, message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

/// MCP tool descriptors. Permissive string-map schema; the (documented) summary
/// carries the arg list, keeps the shim thin while staying useful to the model.
func toolDescriptors() -> [[String: Any]] {
    Tools.all.map { t in
        [
            "name": mcpName(t.id),
            "description": t.summary,
            "inputSchema": [
                "type": "object",
                "properties": [String: Any](),
                "additionalProperties": ["type": "string"],
            ] as [String: Any],
        ]
    }
}

/// Coerce a JSON arguments object into the harness's [String: String].
func stringArgs(_ raw: Any?) -> [String: String] {
    guard let dict = raw as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for (k, v) in dict {
        switch v {
        case let s as String: out[k] = s
        case let b as Bool: out[k] = b ? "true" : "false"
        case let n as NSNumber: out[k] = n.stringValue
        default: out[k] = "\(v)"
        }
    }
    return out
}

func handleToolCall(id: Any, params: [String: Any]) {
    guard let name = params["name"] as? String else {
        replyError(id: id, code: -32602, message: "missing tool name"); return
    }
    guard let tool = toolsByMCPName[name] else {
        reply(id: id, result: ["content": [["type": "text", "text": "❌ unknown tool: \(name)"]],
                               "isError": true])
        return
    }
    let args = stringArgs(params["arguments"])
    let text: String
    var isError = false
    switch HarnessRunner.run(tool, args: args, actor: "mcp", configDir: configDir) {
    case .executed(let output):
        text = output.isEmpty ? "✅ ok" : output
    case .pending(let pid, let preview):
        let impact = preview.map { "\nImpact: \($0)" } ?? ""
        text = "⏸ Destructive action queued for human approval (id=\(pid)).\(impact)\n"
            + "It will NOT run until a human approves it in the Alfos cockpit (menu bar)."
    case .error(let msg):
        text = "❌ \(msg)"
        isError = true
    }
    reply(id: id, result: ["content": [["type": "text", "text": text]], "isError": isError])
}

// MARK: - Dispatch loop

logErr("started, \(Tools.all.count) tools, configDir=\(configDir.path)")

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { continue }
    guard let data = trimmed.data(using: .utf8),
          let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        logErr("parse error: \(trimmed.prefix(200))")
        continue
    }

    let method = msg["method"] as? String
    let id = msg["id"]          // absent → notification (no reply)
    let params = msg["params"] as? [String: Any] ?? [:]

    switch method {
    case "initialize":
        let clientProto = params["protocolVersion"] as? String ?? DEFAULT_PROTOCOL
        if let id {
            reply(id: id, result: [
                "protocolVersion": clientProto,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": SERVER_NAME, "version": SERVER_VERSION],
                // Empty initialize.instructions: seed the approval model so every session learns it at
                // connect, not only if it calls how_it_works.
                "instructions": AlfosGuides.mcpInstructions,
            ])
        }

    case "notifications/initialized":
        break // notification, no reply

    case "ping":
        if let id { reply(id: id, result: [:]) }

    case "tools/list":
        if let id { reply(id: id, result: ["tools": toolDescriptors()]) }

    case "tools/call":
        if let id { handleToolCall(id: id, params: params) }

    default:
        if let id {
            replyError(id: id, code: -32601, message: "method not found: \(method ?? "<nil>")")
        }
    }
}
