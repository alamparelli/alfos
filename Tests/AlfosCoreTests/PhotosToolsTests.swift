import XCTest
@testable import AlfosCore

final class PhotosToolsTests: XCTestCase {
    private let uuid = "FF09E49A-D9A2-4ED0-829D-BE03D0289221"

    func testBareAndFullIDsNormalizeToTheSameForm() throws {
        XCTAssertEqual(try PhotosTools.mediaItemIDs("\(uuid), \(uuid)/L0/001"),
                       ["\(uuid)/L0/001", "\(uuid)/L0/001"])
    }

    func testRejectsMissingAndMalformedIDs() {
        XCTAssertThrowsError(try PhotosTools.mediaItemIDs(" , "))
        XCTAssertThrowsError(try PhotosTools.mediaItemIDs("\(uuid),nope"))
    }

    func testAlbumNameIsRequired() {
        XCTAssertThrowsError(try PhotosTools.albumAdd.build(["album": "  ", "ids": uuid]))
    }

    func testRegisteredAsCreate() {
        XCTAssertEqual(Tools.find("photo.albumAdd")?.effect, .create)
    }

    // MARK: - Regression: script contract

    private func script() throws -> String {
        try PhotosTools.albumAdd.build(["album": "Sketches", "ids": uuid]).script
    }

    func testArgvIsTrimmedAlbumThenIDsInOrder() throws {
        let second = "0A09E49A-D9A2-4ED0-829D-BE03D0289221"
        let argv = try PhotosTools.albumAdd.build(["album": " Sketches ", "ids": "\(uuid),\(second)"]).argv
        XCTAssertEqual(argv, ["Sketches", "\(uuid)/L0/001", "\(second)/L0/001"])
    }

    /// The tool is `.create`, so it skips approval: it must never remove anything.
    func testScriptIsAdditiveOnly() throws {
        let s = try script()
        for verb in ["delete", "remove", "import", "set name"] {
            XCTAssertFalse(s.contains(verb), "unexpected '\(verb)' in an additive tool")
        }
    }

    /// An unknown id must fail before an empty album gets created.
    func testIDsAreResolvedBeforeAlbumCreation() throws {
        let s = try script()
        let resolve = try XCTUnwrap(s.range(of: "get media item id"))
        let create = try XCTUnwrap(s.range(of: "make new album"))
        XCTAssertLessThan(resolve.lowerBound, create.lowerBound)
    }

    func testExistingAlbumIsReused() throws {
        XCTAssertTrue(try script().contains("if (exists album albumName) then"))
    }

    func testPhotosIsPartOfThePermissionPass() {
        XCTAssertTrue(PermissionBootstrap.automationTargets.contains { $0.bundleID == "com.apple.Photos" })
    }

    // MARK: - Regression: photo.albumRename

    func testRenameArgvIsTrimmedOldThenNew() throws {
        let argv = try PhotosTools.albumRename.build(["album": " Old ", "to": " New "]).argv
        XCTAssertEqual(argv, ["Old", "New"])
    }

    func testRenameRequiresBothNames() {
        XCTAssertThrowsError(try PhotosTools.albumRename.build(["album": "Old"]))
        XCTAssertThrowsError(try PhotosTools.albumRename.build(["album": "Old", "to": "  "]))
        XCTAssertThrowsError(try PhotosTools.albumRename.build(["to": "New"]))
    }

    /// Ambiguous source and taken target must both be refused before renaming.
    func testRenameChecksComeBeforeTheRename() throws {
        let s = try PhotosTools.albumRename.build(["album": "Old", "to": "New"]).script
        let unique = try XCTUnwrap(s.range(of: "is not 1 then error"))
        let taken = try XCTUnwrap(s.range(of: "if (exists album newName) then error"))
        let rename = try XCTUnwrap(s.range(of: "set name of target"))
        XCTAssertLessThan(unique.lowerBound, rename.lowerBound)
        XCTAssertLessThan(taken.lowerBound, rename.lowerBound)
        XCTAssertFalse(s.contains("delete"))
    }

    func testRenameIsRegisteredAsCreate() {
        XCTAssertEqual(Tools.find("photo.albumRename")?.effect, .create)
    }
}
