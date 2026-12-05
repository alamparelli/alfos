import Foundation

/// One place for the ISO-8601 "now" strings Alfos writes to the audit log,
/// action queue, rule timestamps, etc., every site used to inline
/// `ISO8601DateFormatter().string(from: Date())`.
public enum Timestamps {
    // MARK: - ISO 8601 (writes)

    /// Current instant formatted as ISO 8601 with internet-date-time options
    /// (`yyyy-MM-dd'T'HH:mm:ssZ`). Same shape `ISO8601DateFormatter()`
    /// produces by default, so callers swapping in here keep the exact wire
    /// format every persisted timestamp uses today.
    public static func now() -> String {
        iso8601(Date())
    }

    /// ISO 8601 string for an arbitrary `Date`. Used by code that needs a
    /// cutoff timestamp (e.g. cache purges with `addingTimeInterval(-ttl)`).
    public static func iso8601(_ date: Date) -> String {
        sharedISOFormatter.string(from: date)
    }

    /// Parse an ISO 8601 timestamp produced by `now()` / `iso8601(_:)` back
    /// into a `Date`. Used by UI code that wants to reformat persisted
    /// timestamps for display. Returns nil for unparseable input so callers
    /// can fall back to showing the raw string.
    public static func parseISO8601(_ raw: String) -> Date? {
        sharedISOFormatter.date(from: raw)
    }

    // MARK: - Private

    private static let sharedISOFormatter = ISO8601DateFormatter()
}
