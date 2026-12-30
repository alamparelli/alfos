import XCTest
@testable import AlfosCore

/// Argument handling of `photo.export`. Nothing here touches the Photos library.
final class PhotoLibraryExportTests: XCTestCase {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c
    }

    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    private func interval(from: String? = nil, to: String? = nil) throws -> DateInterval {
        try PhotoLibraryExport.interval(from: from, to: to, now: date("2027-01-01T08:00:00Z"), calendar: calendar)
    }

    func testDefaultsToTheWholeOfYesterdayInLocalTime() throws {
        let i = try interval()
        XCTAssertEqual(i.start, date("2026-12-30T23:00:00Z"))
        XCTAssertEqual(i.end, date("2026-12-31T23:00:00Z"))
    }

    func testRangeIncludesBothDays() throws {
        let i = try interval(from: "2026-12-20", to: "2026-12-22")
        XCTAssertEqual(i.start, date("2026-12-19T23:00:00Z"))
        XCTAssertEqual(i.end, date("2026-12-22T23:00:00Z"))
    }

    func testLoneFromRunsThroughYesterday() throws {
        XCTAssertEqual(try interval(from: "2026-12-29").end, date("2026-12-31T23:00:00Z"))
    }

    func testDaylightSavingDayIsTwentyFiveHours() throws {
        XCTAssertEqual(try interval(from: "2026-10-25", to: "2026-10-25").duration, 25 * 3600)
    }

    func testBadDatesAreRefused() {
        for bad in ["2026-02-30", "30/12/2026", "yesterday", "2026-12", ""] {
            XCTAssertThrowsError(try interval(from: bad), bad)
        }
        XCTAssertThrowsError(try interval(from: "2026-12-22", to: "2026-12-20"))
    }

    func testSizeIsBounded() throws {
        XCTAssertEqual(try PhotoLibraryExport.pixelSize(nil), 1024)
        XCTAssertEqual(try PhotoLibraryExport.pixelSize("512"), 512)
        for bad in ["0", "99999", "big"] { XCTAssertThrowsError(try PhotoLibraryExport.pixelSize(bad)) }
    }

    func testToolValidatesBeforeRunning() throws {
        let tool = try XCTUnwrap(Tools.find("photo.export"))
        XCTAssertEqual(tool.effect, .create)
        XCTAssertNotNil(tool.nativeRun)
        XCTAssertThrowsError(try tool.build([:]), "dir is required")
        XCTAssertThrowsError(try tool.build(["dir": "relative/path"]))
        XCTAssertNoThrow(try tool.build(["dir": "~/x"]))
    }

    func testListCoversTheWholeLibraryUnlessDatesAreGiven() throws {
        XCTAssertEqual(PhotosTools.list.effect, .read)
        XCTAssertEqual(try PhotosTools.listSelection([:]), .all)
        XCTAssertEqual(try PhotosTools.listSelection(["from": "2026-12-20", "to": "2026-12-20"]),
                       .taken(try PhotoLibraryExport.interval(from: "2026-12-20", to: "2026-12-20")))
        XCTAssertThrowsError(try PhotosTools.list.build(["from": "soon"]))
    }

    func testExportTakesIdsOrDatesButNotBoth() throws {
        let id = "0EDB420B-E9CF-4D75-8F01-A70CC05F7C78"
        XCTAssertEqual(try PhotosTools.exportSelection(["ids": id]), .ids(["\(id)/L0/001"]))
        XCTAssertThrowsError(try PhotosTools.exportSelection(["ids": id, "from": "2026-12-20"]))
        XCTAssertThrowsError(try PhotosTools.exportSelection(["ids": "nope"]))
        XCTAssertThrowsError(try PhotosTools.exportSelection(["ids": ""]), "empty ids must not mean yesterday")
    }
}
