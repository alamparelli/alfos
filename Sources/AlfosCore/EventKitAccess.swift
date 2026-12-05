import Foundation
import EventKit

/// Shared EventKit full-access gate. Calendar and Reminders both bridge EventKit's
/// async authorization to the blocking harness model with a semaphore; this owns
/// that flow so the two services can't drift. `noun` is the System-Settings pane
/// name shown in the error ("Calendars" / "Reminders").
enum EventKitAccess {
    enum AccessError: Error, CustomStringConvertible {
        case denied(String)
        case restricted(String)
        case requestFailed(String)
        var description: String {
            switch self {
            case .denied(let n):
                return "\(n) access not granted. Allow it in System Settings → Privacy & Security → \(n), then retry."
            case .restricted(let n):
                return "\(n) access is restricted by a system policy (MDM/parental controls)."
            case .requestFailed(let m):
                return "EventKit access request failed: \(m)"
            }
        }
    }

    /// Block until full access to `entity` is granted; throw an actionable error
    /// otherwise. `request` is the matching `requestFullAccessTo…` selector.
    static func ensureFull(_ store: EKEventStore, entity: EKEntityType, noun: String,
                           request: (@escaping (Bool, Error?) -> Void) -> Void) throws {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .fullAccess: return
        case .denied: throw AccessError.denied(noun)
        case .restricted: throw AccessError.restricted(noun)
        default: break  // .notDetermined / .writeOnly → request below
        }

        var granted = false
        var reqError: Error?
        let sem = DispatchSemaphore(value: 0)
        request { ok, err in granted = ok; reqError = err; sem.signal() }
        sem.wait()

        if let reqError { throw AccessError.requestFailed(reqError.localizedDescription) }
        guard granted else { throw AccessError.denied(noun) }
    }
}
