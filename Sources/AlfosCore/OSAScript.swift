import Foundation

/// Thin wrapper around `/usr/bin/osascript`. Writes the AppleScript source to a
/// temp file and runs it with positional `argv` (delivered to the script's
/// `on run argv` handler), the file+argv path is the reliable one. Shared by
/// the CLI harness and the menu-bar cockpit.
public enum OSAScript {
    public struct Result {
        public let ok: Bool
        public let output: String
        public let error: String
        public let code: Int32
    }

    /// Wall-clock ceiling for a single osascript invocation. A wedged target app
    /// (Mail / Notes / Messages not responding to the AppleEvent) makes osascript
    /// block indefinitely; without this the whole harness run hangs until launchd
    /// SIGKILLs it or osascript's own AppleEvent timeout (-1712) fires much later
    /// (a wedged AppleScript could hang a run indefinitely). Generous enough for a large-mailbox scan or a first-run TCC consent
    /// prompt, bounded so a true hang can't stall an automation forever.
    public static let defaultTimeout: TimeInterval = 120

    public static func run(_ source: String, _ argv: [String] = [],
                           timeout: TimeInterval = defaultTimeout) -> Result {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfos-\(UUID().uuidString).applescript")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try source.write(to: tmp, atomically: true, encoding: .utf8)
        } catch {
            return Result(ok: false, output: "", error: "failed to write temp script: \(error)", code: -1)
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = [tmp.path] + argv
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return Result(ok: false, output: "", error: "failed to launch osascript: \(error)", code: -1)
        }

        // Anti-hang guard: a timer on a background queue SIGTERMs a wedged process.
        // Killing it closes the pipe write ends, so the blocking reads below return
        // EOF, no async-read plumbing needed. The lock makes the `timedOut` flag
        // visible across the timer thread and this one.
        let lock = NSLock()
        var timedOut = false
        let killer = DispatchWorkItem {
            lock.lock(); timedOut = true; lock.unlock()
            p.terminate()
        }
        if timeout > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        lock.lock(); let didTimeOut = timedOut; lock.unlock()

        if didTimeOut {
            return Result(ok: false, output: "",
                          error: "osascript timed out after \(Int(timeout))s - the target app is unresponsive",
                          code: -1)
        }

        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        return Result(
            ok: p.terminationStatus == 0,
            output: out.trimmingCharacters(in: .whitespacesAndNewlines),
            error: meaningfulError(err),
            code: p.terminationStatus
        )
    }

    /// osascript floods stderr with unrelated system noise (TIS / HIServices
    /// "Connection invalid", "Keyboard Layouts" warnings) alongside the real
    /// diagnostic, especially when launched from a sandboxed parent (e.g. a
    /// terminal agent). Keep only the meaningful AppleScript error so the audit
    /// trail stays legible; this is an auditable harness, the journal must read
    /// clean.
    static func meaningfulError(_ raw: String) -> String {
        let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else { return "" }
        // The actual AppleScript error, stripped of the (deleted) temp-file path.
        for kw in ["syntax error", "script error", "execution error"] {
            if let line = lines.last(where: { $0.contains(kw) }),
               let r = line.range(of: kw) {
                return String(line[r.lowerBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        // Fallback: last line that isn't known system noise.
        let noise = ["TISFileInterrogator", "Connection invalid", "Connection Invalid",
                     "Keyboard Layouts", "hiservices-xpcservice", "message reply handler"]
        let clean = lines.last { line in !noise.contains(where: line.contains) }
        return (clean ?? lines[lines.count - 1]).trimmingCharacters(in: .whitespaces)
    }
}
