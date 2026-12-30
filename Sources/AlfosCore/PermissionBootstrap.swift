import Foundation
import EventKit
import Photos
import CoreServices
#if canImport(AppKit)
import AppKit
#endif

/// One-shot TCC permission setup for the AUTONOMOUS identity.
///
/// On a headless / Mac-mini install there is nobody to answer a permission
/// prompt when a launchd automation fires for the first time, so the access is
/// auto-denied and autonomy silently breaks. This module front-loads every grant
/// the harness needs into a single interactive pass the user runs once at setup:
///
///   • Apple Events (Automation) for each app the harness drives, Mail, Calendar,
///     Reminders, Contacts, Notes, Messages, Finder, System Events. Checked with
///     `AEDeterminePermissionToAutomateTarget`, which prompts WITHOUT launching the
///     target app (unlike `tell application "X"`).
///   • EventKit full access (Calendar events + Reminders).
///   • Contacts (address book).
///
/// CRITICAL: identity. TCC keys an Automation grant on the *responsible* process,
/// and EventKit/Contacts grants on the requesting binary's code identity. The
/// autonomous path is launchd → `alfos`, so this MUST run as `alfos`
/// (be.obsidian-it.alf.cli), never as the cockpit. The cockpit triggers it through
/// `DisclaimedRun` so the spawned `alfos` is its own responsible process; launchd
/// runs already are. Either way the grant is keyed on `alfos`'s stable Developer ID
/// identity and survives app updates (re-prompting only if the signing identity or
/// a bundle id changes).
public enum PermissionBootstrap {

    /// State of one TCC scope. `granted == nil` means "not yet decided" (a prompt
    /// would appear) or "not applicable" (see `detail`).
    public struct ScopeResult: Codable, Sendable {
        public let id: String        // "automation:com.apple.mail" | "calendar" | "reminders" | "contacts"
        public let label: String     // human label, e.g. "Mail (control)"
        public let granted: Bool?
        public let detail: String
    }

    /// Apple Events targets the harness sends `tell application` to (grep of the
    /// tool scripts). Bundle ids are the canonical TCC keys.
    static let automationTargets: [(bundleID: String, label: String)] = [
        ("com.apple.mail",        "Mail"),
        ("com.apple.iCal",        "Calendar"),
        ("com.apple.reminders",   "Reminders"),
        ("com.apple.AddressBook", "Contacts"),
        ("com.apple.Notes",       "Notes"),
        ("com.apple.MobileSMS",   "Messages"),
        ("com.apple.finder",      "Finder"),
        ("com.apple.Photos",      "Photos"),
        ("com.apple.systemevents","System Events"),
    ]

    // MARK: - Public API

    /// Read-only snapshot of every scope. NEVER prompts and NEVER launches an app
    /// (safe to call from the cockpit on appear). Apple Events use
    /// `askUserIfNeeded: false`. An Automation grant can't be read while its target
    /// app is closed (the check returns procNotFound), so for that case we fall back
    /// to the cached outcome of the last `Set up access` pass, otherwise an access
    /// the user already granted would keep showing as "?".
    public static func status() -> [ScopeResult] {
        let cache = loadCache()
        return automationTargets.map { t in automationResult(t.bundleID, t.label, ask: false, cache: cache) }
            + frameworkResults(prompt: false)
    }

    /// Interactive one-shot: triggers a prompt for every scope not yet granted, then
    /// reports the outcome. Run AS the autonomous `alfos` identity (launchd, or the
    /// cockpit via `DisclaimedRun`), running it from a terminal keys the grants to
    /// the terminal instead, which the autonomous path can't reuse.
    ///
    /// Apple Events only prompt while the target app is running (`AEDetermine…`
    /// returns procNotFound otherwise and stays silent), so we launch any closed
    /// target, backgrounded and hidden, before asking, then quit the ones we
    /// started so the user's own open apps are left exactly as they were. The
    /// outcome is cached for the read-only snapshot above.
    public static func probe() -> [ScopeResult] {
        let launched = automationTargets.map { $0.bundleID }.filter { !isRunning($0) }
        for bid in launched { launchHidden(bid) }
        for bid in launched { _ = waitUntilRunning(bid) }

        let results = automationTargets.map { t in automationResult(t.bundleID, t.label, ask: true) }
            + frameworkResults(prompt: true)

        saveCache(results)
        for bid in launched { quit(bid) }
        return results
    }

    /// Plain-text report for the CLI.
    public static func renderText(_ results: [ScopeResult]) -> String {
        results.map { r in
            let mark = r.granted == true ? "✅" : (r.granted == false ? "⛔" : "❓")
            return "\(mark) \(r.label.padding(toLength: 22, withPad: " ", startingAt: 0)) \(r.detail)"
        }.joined(separator: "\n")
    }

    /// JSON for the cockpit to parse.
    public static func renderJSON(_ results: [ScopeResult]) -> String {
        (try? String(data: JSONEncoder().encode(results), encoding: .utf8) ?? "[]") ?? "[]"
    }

    // MARK: - Apple Events (Automation)

    // errAEEventNotPermitted = -1743 (user denied / no usage-string), and
    // errAEEventWouldRequireUserConsent = -1744 (not yet decided, ask==false).
    private static func automationResult(_ bundleID: String, _ label: String, ask: Bool,
                                         cache: [String: Bool] = [:]) -> ScopeResult {
        let id = "automation:\(bundleID)"
        let labelled = "\(label) (control)"
        let st = automationCheck(bundleID: bundleID, ask: ask)
        switch st {
        case 0:
            return ScopeResult(id: id, label: labelled, granted: true, detail: "allowed")
        case -1743:
            return ScopeResult(id: id, label: labelled, granted: false,
                               detail: "denied - allow in System Settings → Privacy & Security → Automation")
        case -1744:
            return ScopeResult(id: id, label: labelled, granted: nil, detail: "not yet granted")
        case -600:
            // procNotFound: the target app isn't running, so a no-prompt check can't
            // read the live grant. Fall back to what the last `Set up access` recorded
            // so an already-granted access doesn't regress to "?". (The interactive
            // pass launches the app first, so it never lands here.)
            if let cached = cache[id] {
                return ScopeResult(id: id, label: labelled, granted: cached,
                                   detail: cached ? "allowed (granted at setup; app closed)"
                                                  : "denied - allow in System Settings → Privacy & Security → Automation")
            }
            return ScopeResult(id: id, label: labelled, granted: nil,
                               detail: "not set up yet - run Set up access")
        default:
            return ScopeResult(id: id, label: labelled, granted: nil,
                               detail: "unavailable (status \(st))")
        }
    }

    private static func automationCheck(bundleID: String, ask: Bool) -> OSStatus {
        var target = AEDesc()
        let bytes = Array(bundleID.utf8)
        let createErr = bytes.withUnsafeBytes { buf -> OSErr in
            AECreateDesc(fourCC("bund"), buf.baseAddress, buf.count, &target)   // typeApplicationBundleID
        }
        guard createErr == noErr else { return OSStatus(createErr) }
        defer { AEDisposeDesc(&target) }
        // typeWildCard ('****') for both class and id: "may I automate this app at all".
        return AEDeterminePermissionToAutomateTarget(&target, fourCC("****"), fourCC("****"), ask)
    }

    private static func fourCC(_ s: String) -> FourCharCode {
        var code: FourCharCode = 0
        for b in s.utf8.prefix(4) { code = (code << 8) + FourCharCode(b) }
        return code
    }

    // MARK: - Target app lifecycle (so a closed app can still be prompted)

    /// "Present enough to determine permission", anything but procNotFound (-600).
    private static func isRunning(_ bundleID: String) -> Bool {
        automationCheck(bundleID: bundleID, ask: false) != -600
    }

    /// Launch a target backgrounded (`-g`) and hidden (`-j`) so the TCC prompt can
    /// fire without the app stealing focus or showing a window.
    private static func launchHidden(_ bundleID: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-j", "-b", bundleID]
        try? p.run()
        p.waitUntilExit()
    }

    private static func waitUntilRunning(_ bundleID: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isRunning(bundleID) { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return isRunning(bundleID)
    }

    /// Quit an app we launched only for the prompt. NSRunningApplication.terminate
    /// is a normal quit request, it needs no Automation grant of its own.
    private static func quit(_ bundleID: String) {
        #if canImport(AppKit)
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            app.terminate()
        }
        #endif
    }

    // MARK: - Setup-outcome cache

    /// Records the last `Set up access` result (scope id → granted) so the read-only
    /// snapshot can report an Automation grant whose target app is currently closed
    /// (the live check can't). EventKit/Contacts read live even when closed, so their
    /// entries here are just harmless extras.
    private static var cacheURL: URL {
        ConfigDir.url.appendingPathComponent("autonomy-grants.json")
    }

    private static func loadCache() -> [String: Bool] {
        guard let data = try? Data(contentsOf: cacheURL),
              let map = try? JSONDecoder().decode([String: Bool].self, from: data)
        else { return [:] }
        return map
    }

    private static func saveCache(_ results: [ScopeResult]) {
        var map = loadCache()
        for r in results where r.granted != nil { map[r.id] = r.granted }
        try? FileManager.default.createDirectory(at: ConfigDir.url, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(map) { try? data.write(to: cacheURL) }
    }

    // MARK: - EventKit + Contacts (keyed on the requesting binary)

    private static func frameworkResults(prompt: Bool) -> [ScopeResult] {
        // CRITICAL: one EKEventStore kept alive across BOTH requests. A store created
        // as an anonymous temporary is deallocated the instant the call returns.
        // Before the async authorization round-trip finishes, which abandons the
        // request: no prompt is shown and the status stays `.notDetermined` (the
        // "asked but nothing happened" symptom). The local below outlives the
        // blocking waits, so the store survives the whole prompt.
        let ek = EKEventStore()
        // Request on .notDetermined OR .writeOnly: a write-only calendar grant (an
        // older / partial decision) must be upgraded to full, else cal.find can't
        // READ events and the row stays stuck red forever.
        let evStatus = EKEventStore.authorizationStatus(for: .event)
        if prompt, evStatus == .notDetermined || evStatus == .writeOnly {
            blockingRequest { ek.requestFullAccessToEvents(completion: $0) }
        }
        let cal = ekResult(id: "calendar", label: "Calendar (events)",
                           status: EKEventStore.authorizationStatus(for: .event))
        if prompt, EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
            blockingRequest { ek.requestFullAccessToReminders(completion: $0) }
        }
        let rem = ekResult(id: "reminders", label: "Reminders",
                           status: EKEventStore.authorizationStatus(for: .reminder))
        // Contacts (read) via CNContactStore was only used by the learning corpus,
        // which is disabled. contact.find / contact.add use the Apple Events
        // "Contacts (control)" grant instead, so this CNContactStore probe is gone.
        return [cal, rem, photosResult(prompt: prompt)]
    }

    /// PhotoKit read access (`photo.export`), separate from the Apple Events grant
    /// that the album tools use.
    private static func photosResult(prompt: Bool) -> ScopeResult {
        if prompt { try? PhotoLibraryExport.ensureAccess() }
        let granted: Bool?, detail: String
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized:    granted = true;  detail = "allowed"
        case .notDetermined: granted = nil;   detail = "not yet granted"
        default:             granted = false; detail = "denied - allow in System Settings → Privacy & Security → Photos"
        }
        return ScopeResult(id: "photos", label: "Photos (library)", granted: granted, detail: detail)
    }

    private static func ekResult(id: String, label: String, status: EKAuthorizationStatus) -> ScopeResult {
        let granted: Bool?
        let detail: String
        switch status {
        case .fullAccess:    granted = true;  detail = "allowed"
        case .notDetermined: granted = nil;   detail = "not yet granted"
        case .writeOnly:     granted = false; detail = "write-only - set Full Access in System Settings → Privacy & Security → Calendars"
        case .denied:        granted = false; detail = "denied - allow in System Settings → Privacy & Security"
        case .restricted:    granted = false; detail = "restricted by system policy"
        @unknown default:    granted = false; detail = "unknown status"
        }
        return ScopeResult(id: id, label: label, granted: granted, detail: detail)
    }


    /// Run an async `(granted, error)` authorization request and block until it
    /// finishes. The framework delivers the completion on its own queue (not the
    /// calling thread), so blocking here doesn't deadlock. The caller MUST keep the
    /// requesting store alive for the whole call, see `frameworkResults`.
    private static func blockingRequest(_ start: (@escaping (Bool, Error?) -> Void) -> Void) {
        let sem = DispatchSemaphore(value: 0)
        start { _, _ in sem.signal() }
        sem.wait()
    }
}
