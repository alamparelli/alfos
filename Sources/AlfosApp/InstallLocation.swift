import Foundation

// Where the running app bundle lives, and what that allows.
//
// Gatekeeper translocation runs a quarantined app from a random read-only mount
// (`/private/var/folders/.../AppTranslocation/<uuid>/d/Alfos.app`) that changes at
// every launch. Anything Alfos writes that embeds its own path (MCP client configs,
// launchd agents, the CLI symlink) would then point at a path that disappears.
// The same applies, to a lesser degree, to an app run from a DMG or Downloads.

enum InstallLocation {
    /// Short form, used for status lines and as the alert title.
    static let moveFirstMessage = "Move Alfos to /Applications first"

    /// Alert body: why the refusal exists.
    static let moveFirstExplanation = "Alfos is running from a temporary or non-standard location (for example straight from a downloaded disk image or the Downloads folder). macOS may mount it at a different path every launch, so any MCP client config or scheduled automation written now would point at a path that no longer exists. Drag Alfos to /Applications, open it from there, then try again."

    /// Shown in the cockpit when `refusesWiring`.
    static let bannerText = "Alfos is running from a temporary or non-standard location. Move it to /Applications to connect agents and schedule automations."

    /// Thrown by paths that must not proceed while wiring is refused.
    struct Refusal: Error, CustomStringConvertible, LocalizedError {
        var description: String { InstallLocation.moveFirstMessage }
        var errorDescription: String? { description }
    }

    private static var bundlePath: String { Bundle.main.bundleURL.path }

    static var isTranslocated: Bool { bundlePath.contains("/AppTranslocation/") }

    static var isInApplications: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix("\(home)/Applications/")
    }

    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// True when writing configs or launchd agents that embed the app path is unsafe.
    /// A translocated app is refused in every configuration; debug builds (which run
    /// from DerivedData) are exempt from the "must be in Applications" rule only.
    static var refusesWiring: Bool {
        isTranslocated || (!isInApplications && !isDebugBuild)
    }

    // MARK: - Command line tool

    private static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/alfos")
    }

    private static var cliSymlinkURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/alfos")
    }

    /// Links `~/.local/bin/alfos` to the helper inside this bundle. Replaces an
    /// existing symlink, never a regular file. Returns the symlink URL.
    @discardableResult
    static func installCLISymlink() throws -> URL {
        if refusesWiring { throw Refusal() }
        let fm = FileManager.default
        let link = cliSymlinkURL
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: link.path) {
            guard attrs[.type] as? FileAttributeType == .typeSymbolicLink else {
                throw NSError(domain: "InstallLocation", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "\(link.path) exists and is not a symlink. Move it away first."])
            }
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: helperURL)
        return link
    }

    /// Human-readable state of `~/.local/bin/alfos`.
    static var cliSymlinkStatus: String {
        let fm = FileManager.default
        let link = cliSymlinkURL
        if let dest = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            return dest == helperURL.path ? "Installed (points to this app)" : "Points elsewhere: \(dest)"
        }
        return fm.fileExists(atPath: link.path) ? "A regular file exists at ~/.local/bin/alfos" : "Not installed"
    }
}
