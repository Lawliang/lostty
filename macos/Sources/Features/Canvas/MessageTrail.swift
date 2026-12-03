#if os(macOS)
import AppKit
import SwiftUI

/// A message between two terminals, shown on the canvas: the sender's card
/// glows pink, a stream of sparkles arcs to the receiver, and the
/// receiver's card glows cyan. A message that was held or kept inside its
/// zone stops halfway and fades grey.
enum MessageTrail {
    /// One message on its way. Frames are in canvas points.
    struct Flight: Identifiable, Equatable {
        let id = UUID()
        var from: CGRect
        var to: CGRect
        /// The receiver's name, for the tag when its card is off screen.
        var name: String?
        var arrives = true
        /// Reduce Motion: the glows, without the stream.
        var still = false
        var start = Date()
    }

    /// Seconds the stream takes, and the receiver's glow after it lands.
    static let travel: TimeInterval = 1.1
    static let glow: TimeInterval = 2.2
    static let senderGlow: TimeInterval = 0.7
    static let sparkLife: TimeInterval = 0.75
    static let sparks = 180
    /// Flights at once; a burst past this is dropped.
    static let limit = 6
    /// From the view's edge to where a stream to an off-screen card ends.
    static let inset: CGFloat = 28
    /// Lostty Settings → Notifications → Show messages between terminals.
    static let offKey = "LosttyMessageTrailOff"

    /// A soft curve: start, control and end.
    struct Arc: Equatable {
        var start: CGPoint
        var control: CGPoint
        var end: CGPoint

        func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(
                x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
        }
    }

    /// `frame` (canvas points) in a view showing `shown` at `zoom`, y down.
    static func place(_ frame: CGRect, shown: CGRect, zoom: CGFloat) -> CGRect {
        CGRect(
            x: (frame.minX - shown.minX) * zoom, y: (frame.minY - shown.minY) * zoom,
            width: frame.width * zoom, height: frame.height * zoom)
    }

    /// Where the line from `rect`'s center toward `point` leaves `rect`.
    static func edge(of rect: CGRect, toward point: CGPoint) -> CGPoint {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let way = CGVector(dx: point.x - center.x, dy: point.y - center.y)
        let scale = min(
            way.dx == 0 ? .infinity : rect.width / 2 / abs(way.dx),
            way.dy == 0 ? .infinity : rect.height / 2 / abs(way.dy))
        guard scale.isFinite else { return center }
        return CGPoint(x: center.x + way.dx * scale, y: center.y + way.dy * scale)
    }

    /// The arc between two cards as placed in a view of `size`, bowing
    /// upward. A card off screen is met at the view's edge toward it;
    /// `clipped` says the receiver was. Nil when neither card shows.
    static func arc(from: CGRect, to: CGRect, size: CGSize) -> (arc: Arc, clipped: Bool)? {
        let view = CGRect(origin: .zero, size: size)
        let sees = (from: from.intersects(view), to: to.intersects(view))
        guard sees.from || sees.to, size.width > 2 * inset, size.height > 2 * inset else { return nil }
        let room = view.insetBy(dx: inset, dy: inset)
        func met(_ rect: CGRect, seen: Bool, other: CGRect) -> CGPoint {
            seen ? edge(of: rect, toward: CGPoint(x: other.midX, y: other.midY))
                : edge(of: room, toward: CGPoint(x: rect.midX, y: rect.midY))
        }
        let start = met(from, seen: sees.from, other: to), end = met(to, seen: sees.to, other: from)
        let length = hypot(end.x - start.x, end.y - start.y)
        let lift = min(120, length * 0.3)
        let control = CGPoint(x: (start.x + end.x) / 2, y: min(start.y, end.y) - lift)
        return (Arc(start: start, control: control, end: end), !sees.to)
    }

    static func ease(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    /// A number in 0..<1 that is always the same for `index` and `salt`.
    static func noise(_ index: Int, _ salt: Int) -> CGFloat {
        var x = UInt64(truncatingIfNeeded: index &* 73_856_093 ^ salt &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return CGFloat((x ^ (x >> 31)) % 10_000) / 10_000
    }
}

@MainActor
final class MessageTrailState: ObservableObject {
    @Published private(set) var flights: [MessageTrail.Flight] = []
    /// What the canvas shows now (canvas points) and its zoom.
    var viewport: () -> (shown: CGRect, zoom: CGFloat) = { (.zero, 1) }

    func fire(_ flight: MessageTrail.Flight) {
        guard flights.count < MessageTrail.limit else { return }
        flights.append(flight)
        let lasts = MessageTrail.travel + MessageTrail.glow + 0.3
        DispatchQueue.main.asyncAfter(deadline: .now() + lasts) { [weak self] in
            self?.flights.removeAll { $0.id == flight.id }
        }
    }
}

struct MessageTrailCanvas: View {
    @ObservedObject var state: MessageTrailState

    private static let pink = (r: 1.0, g: 0.239, b: 0.949)
    private static let cyan = (r: 0.157, g: 0.906, b: 1.0)
    private static let grey = (r: 0.55, g: 0.53, b: 0.58)

    var body: some View {
        TimelineView(.animation(paused: state.flights.isEmpty)) { timeline in
            Canvas { context, size in
                let viewport = state.viewport()
                for flight in state.flights {
                    draw(flight, at: timeline.date, viewport: viewport, size: size, in: &context)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func color(_ t: CGFloat, alpha: CGFloat, arrives: Bool) -> Color {
        let end = arrives ? Self.cyan : Self.grey
        return Color(
            red: Self.pink.r + (end.r - Self.pink.r) * t, green: Self.pink.g + (end.g - Self.pink.g) * t,
            blue: Self.pink.b + (end.b - Self.pink.b) * t, opacity: max(0, min(1, alpha)))
    }

    private func draw(
        _ flight: MessageTrail.Flight, at date: Date, viewport: (shown: CGRect, zoom: CGFloat), size: CGSize,
        in context: inout GraphicsContext
    ) {
        let elapsed = date.timeIntervalSince(flight.start)
        let from = MessageTrail.place(flight.from, shown: viewport.shown, zoom: viewport.zoom)
        let to = MessageTrail.place(flight.to, shown: viewport.shown, zoom: viewport.zoom)
        let radius = CardView.cornerRadius * viewport.zoom
        let travel = flight.still ? 0 : MessageTrail.travel

        if elapsed < MessageTrail.senderGlow {
            glow(from, radius: radius, color: color(0, alpha: 1 - elapsed / MessageTrail.senderGlow, arrives: true), in: &context)
        }
        let landed = elapsed - travel
        if flight.arrives, landed > 0, landed < MessageTrail.glow {
            let alpha = min(1, landed / 0.15) * min(1, (MessageTrail.glow - landed) / 0.8)
            glow(to, radius: radius, color: color(1, alpha: alpha, arrives: true), in: &context)
        }
        guard !flight.still, let (arc, clipped) = MessageTrail.arc(from: from, to: to, size: size) else { return }
        let reach: CGFloat = flight.arrives ? 1 : 0.5
        let progress = MessageTrail.ease(min(1, elapsed / MessageTrail.travel)) * reach

        context.drawLayer { layer in
            layer.blendMode = .plusLighter
            if elapsed < MessageTrail.travel {
                let head = arc.point(progress), tint = color(progress, alpha: 0.9, arrives: flight.arrives)
                layer.fill(
                    Path(ellipseIn: CGRect(x: head.x - 26, y: head.y - 26, width: 52, height: 52)),
                    with: .radialGradient(
                        Gradient(colors: [tint, tint.opacity(0)]), center: head, startRadius: 0, endRadius: 26))
            }
            for index in 0..<MessageTrail.sparks {
                let born = MessageTrail.travel * Double(index) / Double(MessageTrail.sparks)
                let age = elapsed - born
                guard age > 0, age < MessageTrail.sparkLife else { continue }
                let life = 1 - age / MessageTrail.sparkLife
                let along = MessageTrail.ease(born / MessageTrail.travel) * reach
                var point = arc.point(along)
                let drift = CGFloat(age) * 30
                point.x += (MessageTrail.noise(index, 1) - 0.5) * 12 + (MessageTrail.noise(index, 2) - 0.5) * drift
                point.y += (MessageTrail.noise(index, 3) - 0.5) * 12 + (MessageTrail.noise(index, 4) - 0.5) * drift
                let arm = (MessageTrail.noise(index, 5) * 2.2 + 0.6) * (0.6 + life)
                layer.fill(Self.sparkle(at: point, arm: arm), with: .color(color(along, alpha: life, arrives: flight.arrives)))
            }
        }
        if clipped, flight.arrives, let name = flight.name, landed > 0, landed < MessageTrail.glow {
            let alpha = min(1, landed / 0.15) * min(1, (MessageTrail.glow - landed) / 0.8)
            let text = Text("→ \(name)").font(.system(size: 11, weight: .semibold))
                .foregroundColor(color(1, alpha: alpha, arrives: true))
            context.draw(text, at: CGPoint(
                x: min(max(arc.end.x, 60), size.width - 60), y: min(max(arc.end.y, 16), size.height - 16)))
        }
    }

    private func glow(_ rect: CGRect, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
        let path = Path(roundedRect: rect, cornerRadius: radius)
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: color, radius: 14))
            layer.stroke(path, with: .color(color), lineWidth: 2)
        }
    }

    /// A four-point star.
    private static func sparkle(at center: CGPoint, arm: CGFloat) -> Path {
        var path = Path()
        let long = arm * 1.8, short = arm * 0.5
        path.move(to: CGPoint(x: center.x, y: center.y - long))
        path.addLine(to: CGPoint(x: center.x + short, y: center.y - short))
        path.addLine(to: CGPoint(x: center.x + long, y: center.y))
        path.addLine(to: CGPoint(x: center.x + short, y: center.y + short))
        path.addLine(to: CGPoint(x: center.x, y: center.y + long))
        path.addLine(to: CGPoint(x: center.x - short, y: center.y + short))
        path.addLine(to: CGPoint(x: center.x - long, y: center.y))
        path.addLine(to: CGPoint(x: center.x - short, y: center.y - short))
        path.closeSubpath()
        return path
    }
}
#endif
