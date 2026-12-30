import Foundation

/// `photo.*`, the Photos.app surface. Albums only reference photos, and no tool
/// here removes anything, so originals can't be moved, edited or deleted.
public enum PhotosTools {

    public static let all: [Tool] = [list, export, albumAdd, albumRename]

    public static let list = Tool(
        id: "photo.list",
        summary: "List photos, oldest first, as UUID || date taken ([from=YYYY-MM-DD] [to=YYYY-MM-DD]; neither = the whole library). Screenshots and videos are skipped. To find what is new whatever its date, compare with an earlier list: a photo that syncs late keeps its original date. Read-only.",
        effect: .read,
        build: { a in _ = try listSelection(a); return ("", []) },
        nativeRun: { a in try PhotoLibraryExport.list(try listSelection(a)) }
    )

    static func listSelection(_ a: [String: String]) throws -> PhotoLibraryExport.Selection {
        guard a["from"] != nil || a["to"] != nil else { return .all }
        return .taken(try PhotoLibraryExport.interval(from: a["from"], to: a["to"]))
    }

    public static let export = Tool(
        id: "photo.export",
        summary: "Copy photos to a folder as downsized JPEGs named <UUID>.jpg, so they can be looked at (dir, then ids=comma-separated photo UUIDs, or whole local days with [from=YYYY-MM-DD] [to=YYYY-MM-DD], both default to yesterday, [size=1024] longest side in pixels). Screenshots and videos are skipped. Prints UUID || date, the UUIDs photo.albumAdd takes. The library is only read. effect=create.",
        effect: .create,
        build: { a in _ = try exportArgs(a); return ("", []) },
        nativeRun: { a in
            let e = try exportArgs(a)
            return try PhotoLibraryExport.run(e.selection, dir: e.dir, size: e.size)
        }
    )

    private static func exportArgs(_ a: [String: String]) throws -> (selection: PhotoLibraryExport.Selection, dir: URL, size: Int) {
        let dir = (try name(a, "dir") as NSString).expandingTildeInPath
        guard dir.hasPrefix("/") else { throw ToolError.badArg("dir= must be an absolute path") }
        return (try exportSelection(a), URL(fileURLWithPath: dir), try PhotoLibraryExport.pixelSize(a["size"]))
    }

    static func exportSelection(_ a: [String: String]) throws -> PhotoLibraryExport.Selection {
        guard let ids = a["ids"] else {
            return .taken(try PhotoLibraryExport.interval(from: a["from"], to: a["to"]))
        }
        guard a["from"] == nil, a["to"] == nil else { throw ToolError.badArg("pass ids= or from=/to=, not both") }
        return .ids(try mediaItemIDs(ids))
    }

    public static let albumAdd = Tool(
        id: "photo.albumAdd",
        summary: "Add photos to a top-level Photos album, creating it if missing (album, ids=comma-separated photo UUIDs). Originals are untouched. effect=create.",
        effect: .create,
        build: { a in
            (albumAddScript, [try name(a, "album")] + (try mediaItemIDs(a["ids"] ?? "")))
        }
    )

    public static let albumRename = Tool(
        id: "photo.albumRename",
        summary: "Rename a top-level Photos album (album, to). Refuses if album matches 0 or >1 albums, or if the new name is taken. Photos are untouched. effect=create.",
        effect: .create,
        build: { a in (albumRenameScript, [try name(a, "album"), try name(a, "to")]) }
    )

    private static func name(_ a: [String: String], _ key: String) throws -> String {
        guard let v = a[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
            throw ToolError.missingArg(key)
        }
        return v
    }

    /// Photos.app addresses a media item as `<UUID>/L0/001`. Accepts bare UUIDs
    /// or that full form, and rejects anything else before touching the app.
    static func mediaItemIDs(_ raw: String) throws -> [String] {
        let ids = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !ids.isEmpty else { throw ToolError.missingArg("ids") }
        return try ids.map { id in
            let uuid = id.hasSuffix("/L0/001") ? String(id.dropLast("/L0/001".count)) : id
            guard UUID(uuidString: uuid) != nil else { throw ToolError.badArg("not a photo UUID: \(id)") }
            return "\(uuid)/L0/001"
        }
    }
}

// photo.albumAdd, argv: album(1), media item ids(2…). Every id is resolved
// before the album is created, so an unknown id leaves the library unchanged.
private let albumAddScript = """
on run argv
	set albumName to item 1 of argv
	tell application "Photos"
		set picked to {}
		repeat with i from 2 to count of argv
			set end of picked to (get media item id (item i of argv))
		end repeat
		if (exists album albumName) then
			set target to album albumName
		else
			set target to make new album named albumName
		end if
		add picked to target
		return "album: " & (name of target) & " | sent: " & (count of picked) & " | total in album: " & (count of media items of target)
	end tell
end run
"""

// photo.albumRename, argv: album(1), new name(2). Both checks run before the
// rename, so a refusal leaves the library unchanged.
private let albumRenameScript = """
on run argv
	set oldName to item 1 of argv
	set newName to item 2 of argv
	tell application "Photos"
		set hits to (every album whose name is oldName)
		if (count of hits) is not 1 then error "expected exactly 1 album named '" & oldName & "', found " & (count of hits)
		if (exists album newName) then error "an album named '" & newName & "' already exists"
		set target to item 1 of hits
		set name of target to newName
		return "album: " & (name of target) & " | total in album: " & (count of media items of target)
	end tell
end run
"""
