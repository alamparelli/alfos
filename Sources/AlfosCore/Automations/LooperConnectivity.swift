import Foundation
import Network

// Network-reachability guard for the looper. An API-backed agent loop must not
// START offline (it just burns a run on connections that can't open), and an
// in-flight run must ABORT if the network drops OR the machine sleeps mid-run.
// On wake the agent's API sockets are stale (timed out server-side) and a
// resumed session errors out on dead connections. Local script loops never
// consult this: they may do purely-local work and must run offline.
//
// Design: ONE long-lived NWPathMonitor per run publishes a thread-safe
// reachability flag; the pre-flight gate and the wait-loop watchdog just read
// it. Sleep is detected without any IOKit/entitlement: the wait loop measures
// the wall-clock gap between its 2s polls, a gap far larger than the poll
// interval means the process was frozen by system sleep.
final class LooperConnectivity {

    // MARK: Tunables (also the seams the tests assert against)

    /// A poll gap larger than this means the supervisor was frozen by sleep.
    static let sleepJumpThreshold: TimeInterval = 45
    /// Consecutive offline polls (≈ 2s each) before a running loop is aborted.
    static let offlineTicksToAbort = 3
    /// How long to wait at start for the network to come up (absorbs the Wi-Fi
    /// reconnect lag right after a wake) before skipping the run.
    static let graceOnStart: TimeInterval = 30
    /// Exit code recorded for an offline skip / abort. EX_TEMPFAIL (75): a
    /// transient, retry-next-tick condition, mapped to a neutral "offline"
    /// outcome in the cockpit (never a red failure, never the attention dot).
    static let exitOffline: Int32 = 75

    /// Pure watchdog decision: a poll gap this big ⇒ the machine slept mid-run,
    /// so the agent's connections are stale and the run must abort.
    static func slept(gap: TimeInterval) -> Bool { gap > sleepJumpThreshold }

    // MARK: Live reachability

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "be.obsidian-it.alf.looper.net")
    private let lock = NSLock()
    private var _online: Bool

    init() {
        // Seed pessimistic; the first pathUpdate (usually within tens of ms)
        // corrects it. A test/QA override forces offline deterministically.
        _online = false
        if Self.forcedOffline {
            return   // never start the monitor, stays offline
        }
        monitor.pathUpdateHandler = { [weak self] path in
            self?.set(path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    deinit { if !Self.forcedOffline { monitor.cancel() } }

    /// QA / test seam: `ALFOS_FORCE_OFFLINE=1` makes every instance report
    /// offline, so the pre-flight skip and the script-loop exemption can be
    /// exercised without pulling the real network down.
    static var forcedOffline: Bool {
        ProcessInfo.processInfo.environment["ALFOS_FORCE_OFFLINE"] == "1"
    }

    private func set(_ v: Bool) { lock.lock(); _online = v; lock.unlock() }

    var isOnline: Bool {
        if Self.forcedOffline { return false }
        lock.lock(); defer { lock.unlock() }
        return _online
    }

    /// Block up to `seconds` for the network to become reachable. Returns as
    /// soon as it is online (typically a few hundred ms when the link is up),
    /// else `false` after the grace window. Cheap busy-wait at the run's start
    /// only, never inside the hot poll loop.
    func waitForOnline(upTo seconds: TimeInterval) -> Bool {
        if Self.forcedOffline { return false }   // never becomes online, don't burn the grace
        if isOnline { return true }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if isOnline { return true }
        }
        return isOnline
    }
}
