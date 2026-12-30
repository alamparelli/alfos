import AppKit
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Read side of `photo.*`: copies downsized JPEGs out of the Photos library so an
/// agent can look at them. PhotoKit rather than AppleScript because it filters by
/// date without walking the library and renders a small size without downloading
/// full iCloud originals. Never writes to the library.
enum PhotoLibraryExport {

    enum ExportError: Error, CustomStringConvertible {
        case noAccess
        var description: String {
            "Photos access not granted. Allow it in System Settings → Privacy & Security → Photos, then retry."
        }
    }

    /// Whole local days [from, to] as a half-open interval. Both default to
    /// yesterday; a lone `from` runs through yesterday.
    static func interval(from: String?, to: String?, now: Date = Date(),
                         calendar: Calendar = .current) throws -> DateInterval {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
        let end = try to.map { try day($0, calendar) } ?? yesterday
        let start = try from.map { try day($0, calendar) } ?? end
        guard start <= end else { throw ToolError.badArg("from= must not be after to=") }
        return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: end)!)
    }

    private static func day(_ raw: String, _ calendar: Calendar) throws -> Date {
        let p = raw.split(separator: "-").map { Int($0) }
        guard p.count == 3, let y = p[0], let m = p[1], let d = p[2] else {
            throw ToolError.badArg("dates must be YYYY-MM-DD: \(raw)")
        }
        let parts = DateComponents(year: y, month: m, day: d)
        guard let date = calendar.date(from: parts),
              calendar.dateComponents([.year, .month, .day], from: date) == parts else {
            throw ToolError.badArg("dates must be YYYY-MM-DD: \(raw)")
        }
        return date
    }

    static func pixelSize(_ raw: String?) throws -> Int {
        guard let raw else { return 1024 }
        guard let n = Int(raw), (128...4096).contains(n) else {
            throw ToolError.badArg("size= must be 128-4096 pixels")
        }
        return n
    }

    static func ensureAccess() throws {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            let sem = DispatchSemaphore(value: 0)
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }
            sem.wait()
        }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw ExportError.noAccess }
    }

    enum Selection: Equatable {
        case all
        case taken(DateInterval)
        /// Photos.app ids (`<UUID>/L0/001`).
        case ids([String])
    }

    /// One `UUID || date taken` line per photo, oldest first.
    static func list(_ selection: Selection) throws -> String {
        try ensureAccess()
        let stamp = stampFormatter()
        return photos(selection).map { line($0, stamp) }.joined(separator: "\n")
    }

    /// Writes `<UUID>.jpg` per photo and returns the same lines as `list`, for
    /// the photos actually written, then a summary.
    static func run(_ selection: Selection, dir: URL, size: Int) throws -> String {
        try ensureAccess()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = stampFormatter()
        let found = photos(selection)
        var lines: [String] = []
        for asset in found where autoreleasepool(invoking: {
            write(asset, to: dir.appendingPathComponent("\(uuid(asset)).jpg"), size: size)
        }) { lines.append(line(asset, stamp)) }
        lines.append("exported: \(lines.count) | failed: \(found.count - lines.count) | dir: \(dir.path)")
        return lines.joined(separator: "\n")
    }

    /// Still photos, oldest first, screenshots left out.
    private static func photos(_ selection: Selection) -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets: PHFetchResult<PHAsset>
        switch selection {
        case .all:
            assets = PHAsset.fetchAssets(with: .image, options: options)
        case .taken(let span):
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                            span.start as NSDate, span.end as NSDate)
            assets = PHAsset.fetchAssets(with: .image, options: options)
        case .ids(let ids):
            assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        }
        return assets.objects(at: IndexSet(integersIn: 0..<assets.count))
            .filter { $0.mediaType == .image && !$0.mediaSubtypes.contains(.photoScreenshot) }
    }

    private static func uuid(_ asset: PHAsset) -> String { String(asset.localIdentifier.prefix(36)) }

    private static func line(_ asset: PHAsset, _ stamp: ISO8601DateFormatter) -> String {
        "\(uuid(asset)) || \(asset.creationDate.map(stamp.string(from:)) ?? "")"
    }

    private static func stampFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }

    private static func write(_ asset: PHAsset, to url: URL, size: Int) -> Bool {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        var image: NSImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: size, height: size),
                                              contentMode: .aspectFit, options: options) { img, _ in image = img }
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
