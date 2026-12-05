import Foundation
import EventKit

/// Native EventKit reads for the harness.
///
/// AppleScript reads of iCloud calendars (`Agenda Commun`, `Domicile`, …) are
/// unreliable, `whose start date …` returns empty for CalDAV stores and
/// iterating every calendar hangs on holidays (Session 2 finding). EventKit
/// queries the same store directly and sees every calendar, so calendar
/// *reads* go through here. Calendar *writes* (`cal.add`) still use AppleScript
/// against Calendar.app, which works.
///
/// The API is synchronous on purpose: the harness execution model (`OSAScript.run`,
/// `Tool.nativeRun`) is blocking, and the CLI / MCP shim are line-driven. EventKit's
/// async access request is bridged with a semaphore.
///
/// TCC: the requesting binary needs an `NSCalendarsFullAccessUsageDescription`
/// (embedded in the CLI / shim Info.plist via the linker, see Package.swift).
/// On denial we surface an actionable error rather than returning empty.
public enum CalendarService {
    /// Block until full access is granted; throw an actionable error otherwise.
    private static func ensureAccess(_ store: EKEventStore) throws {
        try EventKitAccess.ensureFull(store, entity: .event, noun: "Calendars",
                                      request: store.requestFullAccessToEvents)
    }

    /// Events in the next `days` days across ALL calendars (iCloud included).
    /// Optional case-insensitive title filter (`contains`). One line per event:
    /// `START || CALENDAR || TITLE [@ LOCATION] [🔗 URL]`, oldest first, the same
    /// shape the mail read tools use, so an agent can dedupe before `cal.add`.
    public static func find(days: Int, contains: String?) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)

        // days >= 0 ⇒ window [now, now+days] (future). days < 0 ⇒ [now+days, now]
        // (past) so an agent can look up an event that already happened.
        let now = Date()
        let cal = Calendar.current
        let bound = cal.date(byAdding: .day, value: days, to: now) ?? now.addingTimeInterval(Double(days) * 86_400)
        let start = min(now, bound)
        let end = max(now, bound)

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        var events = store.events(matching: predicate)

        if let needle = contains, !needle.isEmpty {
            events = events.filter { ($0.title ?? "").range(of: needle, options: .caseInsensitive) != nil }
        }
        events.sort { $0.startDate < $1.startDate }

        guard !events.isEmpty else {
            let suffix = (contains?.isEmpty == false) ? " matching \"\(contains!)\"" : ""
            let window = days < 0 ? "past \(-days)" : "next \(days)"
            return "(no events in the \(window) day(s)\(suffix))"
        }

        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.dateFormat = "yyyy-MM-dd"
        let dtFmt = DateFormatter()
        dtFmt.locale = Locale(identifier: "en_US_POSIX")
        dtFmt.dateFormat = "yyyy-MM-dd HH:mm"

        return events.map { ev in
            let when = ev.isAllDay ? "\(dayFmt.string(from: ev.startDate)) (all-day)" : dtFmt.string(from: ev.startDate)
            let calName = ev.calendar?.title ?? "?"
            let title = ev.title ?? "(untitled)"
            let loc = (ev.location?.isEmpty == false) ? " @ \(ev.location!)" : ""
            let link = (ev.url?.absoluteString.isEmpty == false) ? " 🔗 \(ev.url!.absoluteString)" : ""
            return "\(when) || \(calName) || \(title)\(loc)\(link)"
        }.joined(separator: "\n")
    }

    public enum UpdateError: Error, CustomStringConvertible {
        case noMatch(String)
        case ambiguous([String])
        case nothingToChange
        public var description: String {
            switch self {
            case .noMatch(let q): return "no event in range matching \"\(q)\" - nothing to update."
            case .ambiguous(let titles): return "ambiguous: \(titles.count) events match - refine `contains`:\n" + titles.joined(separator: "\n")
            case .nothingToChange: return "no change requested (pass at least one of title / location / notes / url)."
            }
        }
    }

    /// Find the SINGLE event in the next `days` days whose title contains
    /// `needle` (case-insensitive) and apply the supplied fields. Refuses on 0 or
    /// >1 match so a vague filter can't silently edit the wrong event, the
    /// auditable-harness stance: a mutation must hit exactly what was intended.
    public static func update(contains needle: String, days: Int,
                              title: String?, location: String?, notes: String?, url: String?) throws -> String {
        guard title != nil || location != nil || notes != nil || url != nil else { throw UpdateError.nothingToChange }

        let store = EKEventStore()
        try ensureAccess(store)

        let span = max(days, 1)
        let start = Date()
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: span, to: start) ?? start.addingTimeInterval(Double(span) * 86_400)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let matches = store.events(matching: predicate)
            .filter { ($0.title ?? "").range(of: needle, options: .caseInsensitive) != nil }

        guard !matches.isEmpty else { throw UpdateError.noMatch(needle) }
        guard matches.count == 1 else {
            throw UpdateError.ambiguous(matches.map { "  \($0.title ?? "(untitled)") (\($0.calendar?.title ?? "?"))" })
        }

        let ev = matches[0]
        let before = "\(ev.title ?? "(untitled)") @ \(ev.location ?? "-")"
        if let title { ev.title = title }
        if let location { ev.location = location }
        if let notes { ev.notes = notes }
        if let url { ev.url = URL(string: url) }   // free-form link: message://… (mail), https://…, file://…
        try store.save(ev, span: .thisEvent, commit: true)
        let linkOut = ev.url.map { " url=\"\($0.absoluteString)\"" } ?? ""
        return "OK updated [\(before)] → title=\"\(ev.title ?? "")\" location=\"\(ev.location ?? "")\"\(linkOut)"
    }

    /// Find the SINGLE event in the next `days` days whose title contains `needle`
    /// (case-insensitive) and delete it. Refuses on 0 or >1 match so a vague
    /// filter can't delete the wrong event (same stance as `update`).
    public static func delete(contains needle: String, days: Int) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)

        let span = max(days, 1)
        let start = Date()
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: span, to: start) ?? start.addingTimeInterval(Double(span) * 86_400)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let matches = store.events(matching: predicate)
            .filter { ($0.title ?? "").range(of: needle, options: .caseInsensitive) != nil }

        guard !matches.isEmpty else { throw UpdateError.noMatch(needle) }
        guard matches.count == 1 else {
            throw UpdateError.ambiguous(matches.map { "  \($0.title ?? "(untitled)") (\($0.calendar?.title ?? "?"))" })
        }
        let ev = matches[0]
        let label = ev.title ?? "(untitled)"
        try store.remove(ev, span: .thisEvent, commit: true)
        return "OK deleted [\(label)]"
    }
}
