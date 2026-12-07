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

        var id: UUID { panes[0] }
    }

    /// A marker's tag.
    static let tag = CGSize(width: 240, height: 32)
    /// From the window's edge to a tag's side.
    static let margin: CGFloat = 14
    /// From the window's edge to a marker's center, across and down.
    static let inset = CGSize(width: tag.width / 2 + margin, height: tag.height / 2 + margin)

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
                                      name: target.name, title: target.title))
            }
        }
        return markers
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
        let tag = CanvasArrows.tag
        guard state.markers.contains(where: {
            abs($0.center.x - flipped.x) <= tag.width / 2 && abs($0.center.y - flipped.y) <= tag.height / 2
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
/// title on a dark pill with a cyan edge and glow, an arrow pointing at
/// the card, and a count when it stands for more than one.
struct CanvasArrowMarker: View {
    let marker: CanvasArrows.Marker
    private static let cyan = Color(red: 0.157, green: 0.906, blue: 1)

    private var label: String {
        let name = marker.name ?? marker.title ?? "A terminal"
        return marker.name == nil ? name : [name, marker.title].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.cyan)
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
                    .background(Capsule().fill(Self.cyan))
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Self.cyan)
                .rotationEffect(.radians(marker.angle))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(width: CanvasArrows.tag.width, height: CanvasArrows.tag.height)
        .background(Capsule().fill(Color(red: 0.13, green: 0.118, blue: 0.15)))
        .overlay(Capsule().strokeBorder(Self.cyan, lineWidth: 1.5))
        .shadow(color: Self.cyan.opacity(0.55), radius: 10)
        .contentShape(Capsule())
        .help("\(label) is ready")
        .accessibilityElement()
        .accessibilityLabel("\(label) is ready")
        .accessibilityAddTraits(.isButton)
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
