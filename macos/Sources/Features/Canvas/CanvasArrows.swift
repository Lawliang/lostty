#if os(macOS)
import AppKit
import SwiftUI

/// Arrows at the canvas's edges, as in a top-down game: each card off
/// screen whose terminal finished and waits on you shows a tag on the
/// edge nearest it, with its name and title and an arrow pointing its way. Markers that would
/// overlap become one, with a count. Notifications → Arrows in Lostty Settings.
enum CanvasArrows {
    /// A waiting pane and its card's frame, in canvas points.
    struct Target: Equatable {
        let pane: UUID
        var frame: CGRect
        var name: String?
        var title: String?
        /// Its card's zone's color; nil outside every zone.
        var tint: NSColor?
    }

    /// Where a marker sits in the canvas view (points, y down), and the way
    /// its arrow points (radians, 0 is right, y down). Its first pane is
    /// the oldest waiting.
    struct Marker: Equatable, Identifiable {
        var panes: [UUID]
        var center: CGPoint
        var angle: CGFloat
        var name: String?
        var title: String?
        /// The zone color of its first card; nil outside every zone.
        var tint: NSColor?

        var id: UUID { panes[0] }
    }

    /// A marker's tag.
    static let tag = CGSize(width: 240, height: 32)
    /// From the window's edge to a tag's side.
    static let margin: CGFloat = 14
    /// Room round a tag for its arrow.
    static let arrowRoom: CGFloat = 16
    /// From the window's edge to a marker's center, across and down: the
    /// tag and its arrow on screen.
    static let inset = CGSize(width: tag.width / 2 + arrowRoom + margin, height: tag.height / 2 + arrowRoom + margin)

    /// From a tag's middle to its arrow's: just past the tag's edge, the
    /// way `angle` points.
    static func arrowOffset(_ angle: CGFloat) -> CGSize {
        let dx = cos(angle), dy = sin(angle)
        let reach = min(dx == 0 ? .infinity : tag.width / 2 / abs(dx), dy == 0 ? .infinity : tag.height / 2 / abs(dy))
        let out = reach + arrowRoom / 2 + 2
        return CGSize(width: dx * out, height: dy * out)
    }

    /// The markers for `targets`, oldest first, on a view of `size` showing
    /// `shown` (canvas points) at `zoom`. A card any part of which shows
    /// gets none.
    static func markers(_ targets: [Target], shown: CGRect, zoom: CGFloat, size: CGSize) -> [Marker] {
        guard size.width > 2 * inset.width, size.height > 2 * inset.height, zoom > 0 else { return [] }
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let reach = CGSize(width: middle.x - inset.width, height: middle.y - inset.height)
        var markers: [Marker] = []
        for target in targets where !target.frame.intersects(shown) {
            let card = CGPoint(x: (target.frame.midX - shown.minX) * zoom, y: (target.frame.midY - shown.minY) * zoom)
            let way = CGVector(dx: card.x - middle.x, dy: card.y - middle.y)
            let scale = min(way.dx == 0 ? .infinity : reach.width / abs(way.dx),
                            way.dy == 0 ? .infinity : reach.height / abs(way.dy))
            guard scale.isFinite else { continue }
            let center = CGPoint(x: middle.x + way.dx * scale, y: middle.y + way.dy * scale)
            // Tags that would overlap become one.
            if let near = markers.firstIndex(where: {
                abs($0.center.x - center.x) < tag.width && abs($0.center.y - center.y) < tag.height + 6
            }) {
                markers[near].panes.append(target.pane)
            } else {
                markers.append(Marker(panes: [target.pane], center: center, angle: atan2(way.dy, way.dx),
                                      name: target.name, title: target.title, tint: target.tint))
            }
        }
        return markers
    }

    /// The panes whose arrows went between `before` and `after` because
    /// their cards came into `shown`; not those no longer waiting.
    static func reached(before: [Marker], after: [Marker], targets: [Target], shown: CGRect) -> [UUID] {
        let still = Set(after.flatMap(\.panes))
        return before.flatMap(\.panes).filter { pane in
            !still.contains(pane) && targets.contains { $0.pane == pane && $0.frame.intersects(shown) }
        }
    }
}

@MainActor
final class CanvasArrowsState: ObservableObject {
    @Published var markers: [CanvasArrows.Marker] = []
    var open: (UUID) -> Void = { _ in }
}

/// Over the cards, under the notification stack. Clicks pass through but
/// on a marker.
final class CanvasArrowsView: NSHostingView<CanvasArrowsMarkers> {
    let state: CanvasArrowsState

    init() {
        let state = CanvasArrowsState()
        self.state = state
        super.init(rootView: CanvasArrowsMarkers(state: state))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @available(*, unavailable)
    required init(rootView: CanvasArrowsMarkers) { fatalError("init(rootView:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let flipped = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        let tag = CanvasArrows.tag, room = CanvasArrows.arrowRoom
        guard state.markers.contains(where: {
            abs($0.center.x - flipped.x) <= tag.width / 2 + room && abs($0.center.y - flipped.y) <= tag.height / 2 + room
        }) else {
            return nil
        }
        return super.hitTest(point)
    }
}

struct CanvasArrowsMarkers: View {
    @ObservedObject var state: CanvasArrowsState

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(state.markers) { marker in
                CanvasArrowMarker(marker: marker)
                    .position(marker.center)
                    .onTapGesture { state.open(marker.id) }
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.markers.map(\.id))
    }
}

/// A tag like the message trail's "Sent to …": the terminal's name and
/// title on a dark pill with an edge and glow in its zone's color, an arrow pointing at
/// the card, and a count when it stands for more than one.
struct CanvasArrowMarker: View {
    let marker: CanvasArrows.Marker
    /// Its card's zone color, cyan outside every zone.
    private var ink: Color { Color(nsColor: marker.tint ?? CardArrivalFlash.cyan) }

    private var label: String {
        let name = marker.name ?? marker.title ?? "A terminal"
        return marker.name == nil ? name : [name, marker.title].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
            (Text(marker.name ?? marker.title ?? "A terminal").fontWeight(.semibold)
                + Text(marker.name != nil ? marker.title.map { " · \($0)" } ?? "" : "").foregroundColor(.white.opacity(0.7)))
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if marker.panes.count > 1 {
                Text("\(marker.panes.count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(ink))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(width: CanvasArrows.tag.width, height: CanvasArrows.tag.height)
        .background(Capsule().fill(Color(red: 0.13, green: 0.118, blue: 0.15)))
        .overlay(Capsule().strokeBorder(ink, lineWidth: 1.5))
        .shadow(color: ink.opacity(0.55), radius: 10)
        .overlay {
            // Outside the pill, on the side that faces the card.
            CanvasArrowShape()
                .fill(ink)
                .frame(width: 10, height: 12)
                .shadow(color: ink.opacity(0.7), radius: 4)
                .rotationEffect(.radians(marker.angle))
                .offset(CanvasArrows.arrowOffset(marker.angle))
        }
        .frame(width: CanvasArrows.tag.width + 2 * CanvasArrows.arrowRoom, height: CanvasArrows.tag.height + 2 * CanvasArrows.arrowRoom)
        .contentShape(Rectangle())
        .help("\(label) is ready")
        .accessibilityElement()
        .accessibilityLabel("\(label) is ready")
        .accessibilityAddTraits(.isButton)
    }
}

/// A card reached from its arrow flashes twice in the arrow's look: an
/// edge and glow in its zone's color (cyan outside a zone), as thick on
/// screen at any zoom.
enum CardArrivalFlash {
    static let cyan = NSColor(srgbRed: 0.157, green: 0.906, blue: 1, alpha: 1)

    @MainActor
    static func flash(_ card: NSView, zoom: CGFloat, tint: NSColor? = nil) {
        let color = tint ?? cyan
        guard let host = card.layer else { return }
        let edge = CAShapeLayer()
        let width = 2 / zoom
        let radius = CardView.cornerRadius + width / 2
        edge.path = CGPath(roundedRect: card.bounds.insetBy(dx: -width / 2, dy: -width / 2),
                           cornerWidth: radius, cornerHeight: radius, transform: nil)
        edge.fillColor = nil
        edge.strokeColor = color.cgColor
        edge.lineWidth = width
        edge.shadowColor = color.cgColor
        edge.shadowOpacity = 0.9
        edge.shadowRadius = 10 / zoom
        edge.shadowOffset = .zero
        edge.zPosition = 1_001
        edge.opacity = 0
        host.addSublayer(edge)
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [0, 1, 1, 0, 0, 1, 1, 0]
        blink.keyTimes = [0, 0.08, 0.3, 0.42, 0.55, 0.63, 0.85, 1]
        blink.duration = 1.1
        CATransaction.begin()
        CATransaction.setCompletionBlock { edge.removeFromSuperlayer() }
        edge.add(blink, forKey: "arrival")
        CATransaction.commit()
    }
}

/// A triangle pointing right.
struct CanvasArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
#endif
