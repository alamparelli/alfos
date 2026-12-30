import Foundation

/// Command line of a Mistral Vibe run launched by the looper.
///
/// `vibe -p` reads the prompt on stdin, prints the final answer and exits, so
/// completion does not depend on the agent calling `alfos auto-done`.
///
/// Permissions mirror `LooperClaudeArgs`: `smart-approve` lets a classifier run
/// the safe calls, and a headless run denies whatever would still need a human.
/// The environment override matters: a user config with
/// `bypass_tool_permissions = true` silently beats `--approval-policy`, which
/// would turn every automation into a bypass one without the opt-in.
enum LooperVibeArgs {
    static func command(unattendedBypass: Bool, model: String, effort: String?, loopDir: String,
                        cwd: String, addDirs: [String], timeout: Int) -> [String] {
        var c = ["env", "VIBE_BYPASS_TOOL_PERMISSIONS=false", "vibe", "-p",
                 "--approval-policy", unattendedBypass ? "auto-approve" : "smart-approve",
                 "--workdir", cwd, "--trust", "--time-limit", "\(timeout)"]
        for dir in LooperClaudeArgs.extraDirs(loopDir: loopDir, cwd: cwd, addDirs: addDirs) {
            c += ["--add-dir", dir]
        }
        if !model.isEmpty { c += ["--model", model] }
        if let effort { c += ["--thinking", effort] }
        return c
    }
}
