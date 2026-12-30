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

    /// Writes `<UUID>.jpg` per photo, oldest first, and returns one
    /// `UUID || date` line each. Screenshots are skipped.
    static func run(_ span: DateInterval, dir: URL, size: Int) throws -> String {
        try ensureAccess()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                        span.start as NSDate, span.end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)

        var lines: [String] = [], failed = 0
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = .current
        for i in 0..<assets.count {
            let asset = assets.object(at: i)
            if asset.mediaSubtypes.contains(.photoScreenshot) { continue }
            let uuid = String(asset.localIdentifier.prefix(36))
            guard autoreleasepool(invoking: { write(asset, to: dir.appendingPathComponent("\(uuid).jpg"), size: size) })
            else { failed += 1; continue }
            lines.append("\(uuid) || \(asset.creationDate.map(stamp.string(from:)) ?? "")")
        }
        lines.append("exported: \(lines.count) | failed: \(failed) | dir: \(dir.path)")
        return lines.joined(separator: "\n")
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
