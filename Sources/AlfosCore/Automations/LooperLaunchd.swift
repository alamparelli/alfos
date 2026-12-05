import Foundation

extension LooperEngine {

    static var guiDomain: String { "gui/\(getuid())" }

    /// Test seam: when set, `launchctl(_:)` calls this instead of the real binary.
    /// nil in production, so tests never load anything into the real launchd.
    static var launchctlRunner: (([String]) -> (status: Int32, output: String))? = nil

    /// Run `launchctl <args>`; returns (status, stdout+stderr). Never throws.
    @discardableResult
    static func launchctl(_ args: [String]) -> (status: Int32, output: String) {
        if let runner = launchctlRunner { return runner(args) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (p.terminationStatus, out)
    }

    /// (Re)bootstrap the agent into the user's GUI session (bootout first so a
    /// changed plist takes effect). Port of bash `load_agent`.
    static func loadAgent(_ name: String) {
        let plist = plistURL(name).path
        _ = launchctl(["bootout", guiDomain, plist])      // ignore "not loaded"
        _ = launchctl(["bootstrap", guiDomain, plist])
    }

    /// Remove the agent from the GUI session. Port of bash `unload_agent`.
    static func unloadAgent(_ name: String) {
        _ = launchctl(["bootout", guiDomain, plistURL(name).path])
    }
}
