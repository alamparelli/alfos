import AppKit

/// Display geometry for the visible-mode `--screen` placement. Port of the old
/// `libexec/screens.swift`: bounds use AppleScript's top-left origin (measured
/// from the menubar screen), which is exactly what iTerm2's window `bounds`
/// property expects.
public enum LooperScreens {

    public struct Display: Sendable {
        public let index: Int
        public let bounds: String   // "{left, top, right, bottom}"
        public let size: String     // "WxH"
        public let isMain: Bool
    }

    public static func all() -> [Display] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }
        let menubar = screens.first(where: { $0.frame.origin == .zero }) ?? screens[0]
        let refTop = menubar.frame.origin.y + menubar.frame.height
        return screens.enumerated().map { i, s in
            let f = s.frame
            let left = Int(f.origin.x)
            let top = Int(refTop - (f.origin.y + f.height))
            let right = left + Int(f.width)
            let bottom = top + Int(f.height)
            return Display(
                index: i,
                bounds: "{\(left), \(top), \(right), \(bottom)}",
                size: "\(Int(f.width))x\(Int(f.height))",
                isMain: s == NSScreen.main)
        }
    }

    /// iTerm2 `bounds` clause value for a display index, or nil if out of range.
    public static func bounds(index: Int) -> String? {
        all().first(where: { $0.index == index })?.bounds
    }
}
