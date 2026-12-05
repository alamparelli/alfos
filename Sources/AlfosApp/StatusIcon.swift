import AppKit
import SwiftUI

// Menu-bar status icon: "the door". A ring with a single opening, the gate
// between the agent and the Mac. How far the door swings mirrors the autonomy
// mode (panic = sealed shut, guarded = ajar, yolo = wide open), the center
// dot carries attention (approval / proposal / error), and the ring spins
// while the harness is executing something.
//
// MenuBarExtra labels can't run SwiftUI animations (the label is rasterized
// into the status item), so animated states are frame-swapped NSImages
// driven by a timer that only runs while a state actually animates.

struct StatusIconState: Equatable {
    enum Autonomy: Equatable { case panic, guarded, yolo }
    enum Attention: Equatable {
        /// Nothing to report.
        case none
        /// LLM rule proposals waiting in Settings → Policy, quiet, static.
        case proposal
        /// Pending actions waiting for the human, the loud, pulsing one.
        case approval
        /// Last action failed or an automation is red, fixed, not animated:
        /// an error is a stable fact, the icon shouldn't be anxiety-inducing.
        case error
    }

    var autonomy: Autonomy
    var attention: Attention
    /// True while the harness is executing (approve in flight, learning
    /// refresh, automation run), spins the ring.
    var working: Bool

    var isAnimated: Bool { working || attention == .approval }
}

enum StatusIconRenderer {
    /// One full revolution of the working spin.
    static let spinPeriod: TimeInterval = 1.6
    /// One breath of the approval pulse.
    static let pulsePeriod: TimeInterval = 1.2

    static func image(state: StatusIconState, phase: TimeInterval, pointSize: CGFloat = 18) -> NSImage {
        let img = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: false) { rect in
            draw(state: state, phase: phase, in: rect)
            return true
        }
        // Monochrome states ride the template pipeline (auto light/dark +
        // highlight tint); colored states resolve labelColor at draw time
        // instead, the drawingHandler runs with the destination's appearance.
        img.isTemplate = (state.attention == .none)
        return img
    }

    /// The door: one arc per autonomy, as (center angle, length) in degrees.
    /// `nil` = sealed (full ring). The gap is the opening the agent acts
    /// through, 70° ajar for guarded, a gaping 200° for yolo.
    private static func doorArc(_ a: StatusIconState.Autonomy) -> (mid: CGFloat, len: CGFloat)? {
        switch a {
        case .panic:    return nil          // sealed shut
        case .guarded: return (220, 290)   // ajar, gap top-right, the daily face
        case .yolo:     return (270, 160)   // wide open: a half-ring, gate up
        }
    }

    static func draw(state: StatusIconState, phase: TimeInterval, in rect: NSRect) {
        let s = min(rect.width, rect.height)
        let c = NSPoint(x: rect.midX, y: rect.midY)
        // Template states only use the alpha channel (the system recolors);
        // colored states resolve labelColor against the drawing appearance so
        // the ring stays legible on both menu-bar appearances.
        let ink: NSColor = .labelColor

        let radius = 0.36 * s
        let spin: CGFloat = state.working
            ? CGFloat(-(phase / spinPeriod) * 360).truncatingRemainder(dividingBy: 360)
            : 0
        // Panic + working: a sealed ring spinning is invisible, open a thin
        // rotating seam (340° arc) so the motion shows while the ring still
        // reads as shut.
        var door = doorArc(state.autonomy)
        if door == nil, state.working { door = (mid: 220, len: 340) }
        ink.setStroke()
        if let (mid, len) = door {
            let arc = NSBezierPath()
            arc.lineWidth = 0.13 * s
            arc.lineCapStyle = .round
            arc.appendArc(withCenter: c, radius: radius,
                          startAngle: mid + spin - len / 2, endAngle: mid + spin + len / 2)
            arc.stroke()
        } else {
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - radius, y: c.y - radius,
                                                   width: 2 * radius, height: 2 * radius))
            ring.lineWidth = 0.13 * s
            ring.stroke()
        }

        switch state.attention {
        case .none:
            dot(c, radius: 0.07 * s, color: ink)
        case .approval:
            // Breathing amber dot + soft halo: the one state that begs a click.
            let t = (sin(phase / pulsePeriod * 2 * .pi) + 1) / 2
            let r = (0.095 + 0.06 * t) * s
            dot(c, radius: r * 1.5, color: NSColor.systemOrange.withAlphaComponent(0.22))
            dot(c, radius: r, color: .systemOrange)
        case .proposal:
            let r = 0.10 * s
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ring.lineWidth = 0.055 * s
            NSColor.systemOrange.setStroke()
            ring.stroke()
        case .error:
            dot(c, radius: 0.115 * s, color: .systemRed)
        }
    }

    private static func dot(_ center: NSPoint, radius r: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)).fill()
    }
}

/// Owns the animation clock: re-renders at ~12 fps while the state animates,
/// renders a single static frame otherwise. The timer only exists when needed
/// so an idle menu bar costs nothing.
@MainActor
final class StatusIconDriver: ObservableObject {
    @Published private(set) var image: NSImage

    var state = StatusIconState(autonomy: .guarded, attention: .none, working: false) {
        didSet { if state != oldValue { apply() } }
    }

    private var timer: Timer?
    private var epoch = Date()

    init() {
        image = StatusIconRenderer.image(
            state: StatusIconState(autonomy: .guarded, attention: .none, working: false), phase: 0)
    }

    private func apply() {
        timer?.invalidate()
        timer = nil
        if state.isAnimated {
            epoch = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.render() }
            }
        }
        render()
    }

    private func render() {
        image = StatusIconRenderer.image(state: state, phase: Date().timeIntervalSince(epoch))
    }
}

/// MenuBarExtra label, observes the driver directly so frame swaps repaint
/// the status item without round-tripping through CockpitModel.
struct StatusIconLabel: View {
    @ObservedObject var icon: StatusIconDriver

    var body: some View {
        Image(nsImage: icon.image)
    }
}
