import Foundation
import AppKit
import OSLog
import Sparkle

/// Sparkle wiring for the menu-bar (LSUIElement) Alfos app.
///
/// Builds a *manual* `SPUUpdater` (not `SPUStandardUpdaterController`) so we own
/// the lifecycle and can keep auto-download OFF, an accessory app never
/// surfaces a modal during the session if Sparkle silently downloads and queues
/// the install for quit, so we want Sparkle's "Update Available" alert to fire
/// as soon as a background check finds something.
///
/// Graceful degradation: Debug builds carry no `SUPublicEDKey` in Info.plist
/// (release.sh injects it only for release), so `start()` throws in Debug. We
/// catch it, log, and leave `canCheckForUpdates = false`, the app launches and
/// runs normally; the "Check for Updates…" button is just disabled. Do NOT add
/// the key to fix this; release.sh owns it.
@MainActor
final class UpdaterManager: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdaterManager()

    /// Hosted as a GitHub Release asset; latest/download always resolves to the newest non-draft release. Provided via
    /// the `feedURLString(for:)` delegate so the feed resolves in every build
    /// config regardless of whether Info.plist carries `SUFeedURL`.
    static let feedURL = "https://github.com/alamparelli/alfos/releases/latest/download/appcast.xml"

    private let log = Logger(subsystem: "be.obsidian-it.alf", category: "Updater")

    private var updater: SPUUpdater?

    /// False when Sparkle could not start (e.g. no `SUPublicEDKey` in Debug).
    /// Drives the About pane's "Check for Updates…" enablement.
    @Published private(set) var canCheckForUpdates = false

    /// Set from the `didFindValidUpdate` delegate so the About pane can show a
    /// passive "Update available" row alongside Sparkle's own modal.
    @Published private(set) var updateAvailable = false
    @Published private(set) var availableVersion: String?

    private override init() {
        super.init()
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main,
                                 applicationBundle: .main,
                                 userDriver: driver,
                                 delegate: self)
        do {
            try updater.start()
            updater.automaticallyChecksForUpdates = true
            updater.automaticallyDownloadsUpdates = false   // see type doc, keep OFF for menu-bar app
            updater.updateCheckInterval = 86_400            // once a day
            self.updater = updater
            canCheckForUpdates = true
            log.info("Sparkle started, feed: \(Self.feedURL, privacy: .public)")
        } catch {
            // Expected in Debug (no SUPublicEDKey). Degrade gracefully, the app
            // must still launch and run; the updater is simply unavailable.
            log.error("Sparkle failed to start, updates disabled: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// User-initiated check from About. Activate first so Sparkle's window
    /// surfaces in front of whatever the user is doing, an accessory app stays
    /// behind the active app otherwise.
    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        updater?.checkForUpdates()
    }

    // MARK: - SPUUpdaterDelegate

    /// Supply the feed here (not via Info.plist) so it works in every build
    /// config. `nonisolated` to match the protocol; reads only an immutable
    /// static, so no actor hop needed.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        Self.feedURL
    }

    /// Mirror Sparkle's own modal with a passive About-pane row. Hop to the main
    /// actor to mutate @Published state.
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in
            self.updateAvailable = true
            self.availableVersion = version
        }
    }
}
