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
        /// The receiver's card and name, for the tag when it's off screen.
        var card: UUID
        var name: String?
        var arrives = true
        /// Reduce Motion: the glows, without the stream.
        var still = false
        var start = Date()
    }

    /// Seconds the stream takes, and the receiver's glow after it lands.
    static let travel: TimeInterval = 1.1
    static let glow: TimeInterval = 2.2
    /// How long the tag for an off-screen receiver stays after the stream
    /// lands, and its size, for clicks.
    static let tagLife: TimeInterval = 7
    static let tagSize = CGSize(width: 240, height: 40)

    /// A tag at the view's edge naming an off-screen receiver; a click
    /// goes to its card.
    struct Tag: Identifiable, Equatable {
        var id: UUID
        var card: UUID
        var name: String
        var center: CGPoint
        var opacity: Double
    }

    /// The tags to show at `date` in a view of `size` showing `shown` at `zoom`.
    static func tags(_ flights: [Flight], at date: Date, shown: CGRect, zoom: CGFloat, size: CGSize) -> [Tag] {
        flights.compactMap { flight in
            let landed = date.timeIntervalSince(flight.start) - (flight.still ? 0 : travel)
            guard flight.arrives, let name = flight.name, landed > 0, landed < tagLife,
                  let found = arc(from: place(flight.from, shown: shown, zoom: zoom),
                                  to: place(flight.to, shown: shown, zoom: zoom), size: size),
                  found.clipped else { return nil }
            let half = CGSize(width: tagSize.width / 2 + 8, height: tagSize.height / 2 + 8)
            let center = CGPoint(
                x: min(max(found.arc.end.x, half.width), size.width - half.width),
                y: min(max(found.arc.end.y, half.height), size.height - half.height))
            return Tag(id: flight.id, card: flight.card, name: name, center: center,
                       opacity: min(1, landed / 0.2) * min(1, (tagLife - landed) / 0.8))
        }
    }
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
    /// A tag was clicked: go to its card.
    var open: (UUID) -> Void = { _ in }
    /// Where the tags are drawn now (view points, y down), for clicks.
    var tagFrames: [CGRect] = []

    func fire(_ flight: MessageTrail.Flight) {
        guard flights.count < MessageTrail.limit else { return }
        flights.append(flight)
        let lasts = MessageTrail.travel + max(MessageTrail.glow, MessageTrail.tagLife) + 0.3
        DispatchQueue.main.asyncAfter(deadline: .now() + lasts) { [weak self] in self?.end(flight.id) }
    }

    func end(_ id: UUID) {
        flights.removeAll { $0.id == id }
        if flights.isEmpty { tagFrames = [] }
    }
}

/// "Message sent to wt-41", on a raised pill with a cyan edge and glow.
struct MessageTrailTag: View {
    let name: String
    private static let cyan = Color(red: 0.157, green: 0.906, blue: 1)

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.cyan)
            Text("Sent to \(name)").font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Self.cyan)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(maxWidth: MessageTrail.tagSize.width, minHeight: 32)
        .fixedSize()
        .background(Capsule().fill(Color(red: 0.13, green: 0.118, blue: 0.15)))
        .overlay(Capsule().strokeBorder(Self.cyan, lineWidth: 1.5))
        .shadow(color: Self.cyan.opacity(0.55), radius: 10)
        .contentShape(Capsule())
    }
}

struct MessageTrailCanvas: View {
    @ObservedObject var state: MessageTrailState

    private static let pink = (r: 1.0, g: 0.239, b: 0.949)
    private static let cyan = (r: 0.157, g: 0.906, b: 1.0)
    private static let grey = (r: 0.55, g: 0.53, b: 0.58)

    var body: some View {
        TimelineView(.animation(paused: state.flights.isEmpty)) { timeline in
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let viewport = state.viewport()
                        for flight in state.flights {
                            draw(flight, at: timeline.date, viewport: viewport, size: size, in: &context)
                        }
                    }
                    .allowsHitTesting(false)
                    ForEach(tags(at: timeline.date, size: geometry.size)) { tag in
                        Button {
                            state.open(tag.card)
                            state.end(tag.id)
                        } label: {
                            MessageTrailTag(name: tag.name)
                        }
                        .buttonStyle(.plain)
                        .help("Go to \(tag.name)")
                        .accessibilityLabel("Message sent to \(tag.name). Go to it.")
                        .opacity(tag.opacity)
                        .position(tag.center)
                    }
                }
            }
        }
    }

    private func tags(at date: Date, size: CGSize) -> [MessageTrail.Tag] {
        let viewport = state.viewport()
        let tags = MessageTrail.tags(state.flights, at: date, shown: viewport.shown, zoom: viewport.zoom, size: size)
        state.tagFrames = tags.map {
            CGRect(x: $0.center.x - MessageTrail.tagSize.width / 2, y: $0.center.y - MessageTrail.tagSize.height / 2,
                   width: MessageTrail.tagSize.width, height: MessageTrail.tagSize.height)
        }
        return tags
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
        guard !flight.still, let (arc, _) = MessageTrail.arc(from: from, to: to, size: size) else { return }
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

/// Over the cards. Clicks pass through but on a tag.
final class MessageTrailView: NSHostingView<MessageTrailCanvas> {
    let state: MessageTrailState

    init() {
        let state = MessageTrailState()
        self.state = state
        super.init(rootView: MessageTrailCanvas(state: state))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @available(*, unavailable)
    required init(rootView: MessageTrailCanvas) { fatalError("init(rootView:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isOnTag(point) ? super.hitTest(point) : nil
    }

    /// Whether `point` (in the superview) is on a tag.
    func isOnTag(_ point: NSPoint) -> Bool {
        let local = convert(point, from: superview)
        let flipped = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        return state.tagFrames.contains { $0.contains(flipped) }
    }
}
#endif
