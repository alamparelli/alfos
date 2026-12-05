import Foundation
import EventKit

/// Native EventKit reads/writes for Reminders.
///
/// AppleScript's Reminders dictionary only sees TOP-LEVEL lists, a list nested
/// in a group/folder (e.g. an "Archived" group) is invisible to
/// `tell application "Reminders"`, and groups aren't scriptable at all. EventKit
/// sees every reminder list flat (a group isn't an EventKit concept), so list
/// enumeration, completed-clearing and list deletion go through here. Creating /
/// renaming / completing individual reminders still use AppleScript, they work
/// on the visible lists; routing those through EventKit too is a follow-up.
///
/// Synchronous on purpose (the harness execution model is blocking / line-driven);
/// EventKit's async access request + reminder fetch are bridged with a semaphore.
///
/// TCC: the requesting binary needs `NSRemindersFullAccessUsageDescription`
/// (embedded in the CLI / shim Info.plist via the linker, see Package.swift).
public enum RemindersService {
    public enum RemError: Error, CustomStringConvertible {
        case noList(String)
        case noMatch(String)
        case ambiguous(String, Int)
        case badDate(String)
        public var description: String {
            switch self {
            case .noList(let n):
                return "no Reminders list named \"\(n)\"."
            case .noMatch(let q):
                return "no incomplete reminder whose name contains \"\(q)\"."
            case .ambiguous(let q, let n):
                return "\(n) incomplete reminders match \"\(q)\" - make name= unique (or scope with list=)."
            case .badDate(let s):
                return "can't parse due=\"\(s)\" - use YYYY-MM-DD or \"YYYY-MM-DD HH:MM\"."
            }
        }
    }

    /// Block until full access is granted; throw an actionable error otherwise.
    private static func ensureAccess(_ store: EKEventStore) throws {
        try EventKitAccess.ensureFull(store, entity: .reminder, noun: "Reminders",
                                      request: store.requestFullAccessToReminders)
    }

    /// Fetch reminders (complete + incomplete) for the given calendars (nil = all),
    /// bridging EventKit's async fetch with a semaphore.
    private static func fetchAll(_ store: EKEventStore, calendars: [EKCalendar]?) -> [EKReminder] {
        let predicate = store.predicateForReminders(in: calendars)
        var result: [EKReminder] = []
        let sem = DispatchSemaphore(value: 0)
        store.fetchReminders(matching: predicate) { rems in
            result = rems ?? []
            sem.signal()
        }
        sem.wait()
        return result
    }

    /// Reminder lists matching `name` exactly (there can be >1, Reminders allows
    /// duplicate titles), or all lists when `name` is nil/empty.
    private static func calendars(_ store: EKEventStore, named name: String?) -> [EKCalendar] {
        let all = store.calendars(for: .reminder)
        guard let name, !name.isEmpty else { return all }
        return all.filter { $0.title == name }
    }

    /// Reminders in the list(s) titled `name` (nil/empty = all lists), fetched via
    /// the all-lists predicate then filtered by calendar id. EventKit's per-calendar
    /// `predicateForReminders(in:)` has been observed to DROP completed reminders (a
    /// scoped fetch of a list with 25 done returned only its 3 active), so scoping in
    /// Swift over the full fetch is the reliable path. Throws `noList` when `name` is
    /// given but matches nothing.
    private static func reminders(_ store: EKEventStore, inListNamed name: String?) throws -> [EKReminder] {
        let all = fetchAll(store, calendars: nil)
        guard let name, !name.isEmpty else { return all }
        let ids = Set(calendars(store, named: name).map { $0.calendarIdentifier })
        guard !ids.isEmpty else { throw RemError.noList(name) }
        return all.filter { ids.contains($0.calendar?.calendarIdentifier ?? "") }
    }

    private static func dueDate(_ r: EKReminder) -> Date? {
        guard let comps = r.dueDateComponents else { return nil }
        return Calendar.current.date(from: comps)
    }

    /// Every reminder list, FLAT, groups included, with active/completed counts.
    /// One line per list: `TITLE || active=N || done=M`. This is the read that
    /// `reminder.lists` (AppleScript) couldn't do: it hid grouped lists entirely.
    public static func listAll() throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)
        let cals = store.calendars(for: .reminder)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        guard !cals.isEmpty else { return "(no reminder lists)" }

        let all = fetchAll(store, calendars: nil)
        var counts: [String: (active: Int, done: Int)] = [:]
        for r in all {
            guard let id = r.calendar?.calendarIdentifier else { continue }
            var t = counts[id] ?? (0, 0)
            if r.isCompleted { t.done += 1 } else { t.active += 1 }
            counts[id] = t
        }
        return cals.map { c in
            let t = counts[c.calendarIdentifier] ?? (0, 0)
            return "\(c.title) || active=\(t.active) || done=\(t.done)"
        }.joined(separator: "\n")
    }

    /// Reminders in one list (nil/empty = all), oldest due first. One line per
    /// reminder: `list || todo|done || due || name`.
    public static func find(list: String?, includeCompleted: Bool, limit: Int) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)
        var rems = try reminders(store, inListNamed: list)
        if !includeCompleted { rems = rems.filter { !$0.isCompleted } }
        rems.sort { (dueDate($0) ?? .distantFuture) < (dueDate($1) ?? .distantFuture) }
        if limit > 0 && rems.count > limit { rems = Array(rems.prefix(limit)) }
        guard !rems.isEmpty else { return "(no reminders)" }

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return rems.map { r in
            let status = r.isCompleted ? "done" : "todo"
            let due = dueDate(r).map { fmt.string(from: $0) } ?? ""
            return "\(r.calendar?.title ?? "?") || \(status) || \(due) || \(r.title ?? "")"
        }.joined(separator: "\n")
    }

    /// Parse a due string: date-only "yyyy-MM-dd" keeps the reminder all-day;
    /// "yyyy-MM-dd HH:mm" carries a time-of-day into the due components.
    private static func parseDue(_ s: String) throws -> (comps: DateComponents, date: Date) {
        for pattern in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = pattern
            if let d = fmt.date(from: s) {
                var units: Set<Calendar.Component> = [.year, .month, .day]
                if pattern.contains("HH") { units.formUnion([.hour, .minute]) }
                return (Calendar.current.dateComponents(units, from: d), d)
            }
        }
        throw RemError.badDate(s)
    }

    /// Set a new due date on the SINGLE incomplete reminder whose title contains
    /// `name` (case-insensitive), in [list] (nil = all lists). Refuses on 0 or
    /// >1 match so a vague name can't move the wrong reminder. Absolute-date
    /// alarms are shifted by the same delta so the notification follows the due.
    public static func update(name: String, list: String?, due: String) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)
        let matches = try reminders(store, inListNamed: list)
            .filter { !$0.isCompleted && ($0.title ?? "").localizedCaseInsensitiveContains(name) }
        guard matches.count == 1, let r = matches.first else {
            if matches.isEmpty { throw RemError.noMatch(name) }
            throw RemError.ambiguous(name, matches.count)
        }
        let (comps, newDue) = try parseDue(due)
        let oldDue = dueDate(r)
        if let oldDue {
            let delta = newDue.timeIntervalSince(oldDue)
            for alarm in r.alarms ?? [] {
                if let abs = alarm.absoluteDate {
                    alarm.absoluteDate = abs.addingTimeInterval(delta)
                }
            }
        }
        r.dueDateComponents = comps
        try store.save(r, commit: true)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        let old = oldDue.map { fmt.string(from: $0) } ?? "(none)"
        return "OK \"\(r.title ?? name)\" due \(old) -> \(due) (list \"\(r.calendar?.title ?? "?")\")"
    }

    /// Create a reminder in the list titled `list` (nil/empty = the default list
    /// for new reminders), with optional `due` and `notes`. Native EventKit so it
    /// reaches grouped lists AppleScript can't AND never hangs on an AppleEvent
    /// timeout (the -1712 that stalled the morning-brief automation, reminder tools blocked on AppleEvent timeouts). A
    /// date-only due keeps the reminder all-day; a "yyyy-MM-dd HH:mm" due carries
    /// a time and gets an alarm so it actually notifies. Throws `noList` when
    /// `list` is given but matches nothing.
    public static func add(name: String, list: String?, due: String, notes: String) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)

        let r = EKReminder(eventStore: store)
        r.title = name
        if let list, !list.isEmpty {
            guard let cal = calendars(store, named: list).first else { throw RemError.noList(list) }
            r.calendar = cal
        } else {
            guard let def = store.defaultCalendarForNewReminders() else {
                throw RemError.noList("(default)")
            }
            r.calendar = def
        }
        if !notes.isEmpty { r.notes = notes }

        var dueSuffix = ""
        if !due.isEmpty {
            let (comps, d) = try parseDue(due)
            r.dueDateComponents = comps
            let timed = comps.hour != nil
            // An all-day due date doesn't fire a notification on its own; a timed
            // one gets an absolute alarm so the reminder actually alerts.
            if timed { r.addAlarm(EKAlarm(absoluteDate: d)) }
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = timed ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
            dueSuffix = " due \(fmt.string(from: d))"
        }
        try store.save(r, commit: true)
        return "OK reminder \"\(name)\" created in \"\(r.calendar?.title ?? "?")\"\(dueSuffix)"
    }

    /// Count completed reminders in one list (nil/empty = all), for the
    /// approval-card preview. Returns 0 on an unknown list (preview, not an error).
    public static func completedCount(list: String?) -> Int {
        let store = EKEventStore()
        guard (try? ensureAccess(store)) != nil else { return 0 }
        return ((try? reminders(store, inListNamed: list)) ?? []).filter { $0.isCompleted }.count
    }

    /// Total reminder count of a list (active + completed), for the deleteList
    /// preview. Returns 0 on an unknown list.
    public static func listCount(name: String) -> Int {
        let store = EKEventStore()
        guard (try? ensureAccess(store)) != nil else { return 0 }
        return ((try? reminders(store, inListNamed: name)) ?? []).count
    }

    /// Delete ONLY completed reminders in one list (nil/empty = all). Active
    /// reminders are never touched.
    public static func clearCompleted(list: String?) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)
        let done = try reminders(store, inListNamed: list).filter { $0.isCompleted }
        for r in done { try store.remove(r, commit: false) }
        try store.commit()
        let scope = (list?.isEmpty == false) ? "list \"\(list!)\"" : "all lists"
        return "OK deleted \(done.count) completed reminder(s) from \(scope)"
    }

    /// Delete a list AND every reminder in it. Deletes all lists with that exact
    /// title (Reminders allows duplicates). EventKit removes grouped lists too.
    public static func deleteList(name: String) throws -> String {
        let store = EKEventStore()
        try ensureAccess(store)
        let match = calendars(store, named: name)
        guard !match.isEmpty else { throw RemError.noList(name) }
        var n = 0
        for c in match {
            try store.removeCalendar(c, commit: false)
            n += 1
        }
        try store.commit()
        return "OK deleted list \"\(name)\"" + (n > 1 ? " (\(n) lists shared that name)" : "")
    }
}
