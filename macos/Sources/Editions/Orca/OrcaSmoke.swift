#if os(macOS)
import SwiftUI

/// Marks the words a working row's smoke keeps clear of.
struct OrcaSmokeText: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// The words `orcaSmoke` keeps clear of.
    func orcaSmokeText() -> some View {
        anchorPreference(key: OrcaSmokeText.self, value: .bounds) { $0 }
    }

    /// Smoke across the whole row while its agent works, low under the
    /// words marked with `orcaSmokeText`, in its zone's color (`tint`; nil
    /// outside every zone).
    func orcaSmoke(working: Bool, tint: NSColor?) -> some View {
        backgroundPreferenceValue(OrcaSmokeText.self) { text in
            GeometryReader { geometry in
                OrcaSmoke(working: working, size: geometry.size, textRight: text.map { geometry[$0].maxX },
                          ink: tint.map(Color.init(nsColor:)) ?? OrcaSmokeSim.ink)
            }
        }
    }
}

/// A working row's background (Advected Smoke, Gemini's version 4):
/// wisps of ASCII drift in from the left across the whole row. Under the
/// words they stay in a band along the bottom; past the words they open to
/// full height, then fade out on the same slant a little further on. A
/// hairline along the bottom follows them, all in the zone's color. When the work ends no new wisp
/// starts, and the ones in the air drift out.
struct OrcaSmoke: View {
    let working: Bool
    let size: CGSize
    let textRight: CGFloat?
    let ink: Color
    @State private var sim = OrcaSmokeSim()
    /// Drawing: while working, and until the last wisp is gone.
    @State private var live = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = OrcaSmokeSim.Shape(size: size, textRight: textRight)
        Group {
            if reduceMotion {
                // No motion: one still frame while it works.
                if working { Canvas { context, _ in sim.draw(&context, shape, ink: ink) } }
            } else if live {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { timeline in
                    Canvas { context, _ in
                        sim.step(to: timeline.date, emitting: working, shape)
                        sim.draw(&context, shape, ink: ink)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            // Already working when it appears: mid-drift, not an empty start.
            if working {
                sim.warm(shape)
                live = true
            }
        }
        .onChange(of: working) { _, now in
            if now {
                live = true
            } else {
                Task { @MainActor in
                    // The longest a wisp lives.
                    try? await Task.sleep(for: .seconds(shape.longestLife + 0.5))
                    if !working { live = false }
                }
            }
        }
    }
}

/// The smoke's wisps and how they draw, ported from the design's
/// `step`, `draw`, `wakeMask` and `noise`.
final class OrcaSmokeSim {
    /// The row it fills: wider rows get faster, longer-lived, more frequent
    /// wisps, so they cross it as they cross a 140 point patch.
    struct Shape {
        let width: Double
        let height: Double
        let textRight: Double?
        let scale: Double
        let root: Double

        init(size: CGSize, textRight: CGFloat?) {
            width = max(1, Double(size.width))
            height = max(1, Double(size.height))
            // The design pads the words' box by 4 points.
            self.textRight = textRight.map { Double($0) + 4 }
            scale = width / 140
            root = scale.squareRoot()
        }

        var longestLife: Double { 5.5 * root }
    }

    private struct Wisp {
        var x: Double
        let y: Double
        let speed: Double
        let phase: Double
        var age = 0.0
        let life: Double
        let amplitude: Double
        let seed: Double
        var centerY = 0.0
    }

    /// Outside every zone: the title's off-white.
    static let ink = Color(red: 232.0 / 255, green: 226.0 / 255, blue: 242.0 / 255)

    private static let ramp = Array(" ·.:;-=+#").map(String.init)
    private static let columnStep = 6.0, rowStep = 6.5
    /// How far the smoke takes to open past the words, and to fade at its end.
    private static let opening = 28.0
    /// Where the fade ends past the words, at mid height; it leans with the
    /// opening, further right near the top.
    private static let reach = 150.0, lean = 0.82

    private var wisps: [Wisp] = []
    private var untilNext = 0.0
    private var last: Date?

    /// Runs it ahead, as if it had been working a while.
    func warm(_ shape: Shape) {
        for _ in 0..<Int(55 * shape.root) { advance(1.0 / 15, emitting: true, shape) }
    }

    func step(to date: Date, emitting: Bool, _ shape: Shape) {
        let elapsed = last.map { date.timeIntervalSince($0) } ?? 0
        last = date
        advance(min(0.15, max(0, elapsed)), emitting: emitting, shape)
    }

    private func advance(_ dt: Double, emitting: Bool, _ shape: Shape) {
        if emitting {
            untilNext -= dt
            if untilNext <= 0 {
                // Most wisps start low, in the band under the words.
                let y: Double = .random(in: 0..<1) < 0.6 ? 34 + .random(in: 0..<10) : 12 + .random(in: 0..<24)
                wisps.append(Wisp(
                    x: -10 - Double.random(in: 0..<12), y: y, speed: (24 + Double.random(in: 0..<29)) * shape.root,
                    phase: Double.random(in: 0..<6.28), life: (3.5 + Double.random(in: 0..<2)) * shape.root,
                    amplitude: (4 + Double.random(in: 0..<9)) * 0.85, seed: Double.random(in: 0..<1000)))
                untilNext = (0.18 + Double.random(in: 0..<0.28)) / shape.root
            }
        }
        for index in wisps.indices {
            wisps[index].age += dt
            wisps[index].x += wisps[index].speed * dt
            let wisp = wisps[index]
            wisps[index].centerY = wisp.y
                + sin(wisp.phase + wisp.age * 1.5) * wisp.amplitude * (0.5 + wisp.x / (180 * shape.scale))
        }
        wisps.removeAll { $0.x >= shape.width + 45 || $0.age >= $0.life }
    }

    func draw(_ context: inout GraphicsContext, _ shape: Shape, ink: Color) {
        guard !wisps.isEmpty else { return }
        let glyphs = Self.ramp.map { context.resolve(Text($0).font(.system(size: 9, design: .monospaced)).foregroundStyle(ink)) }
        let width = shape.width, height = shape.height
        for x in stride(from: 3.0, to: width, by: Self.columnStep) {
            let column = Self.clamp((width - x) / (58 * shape.root))
            let fade = { (y: Double) -> Double in
                guard let right = shape.textRight else { return column }
                let end = right + Self.reach + (height / 2 - y) * Self.lean
                return min(column, Self.smooth(Self.clamp((end - x) / Self.opening)))
            }
            guard fade(0) > 0.01 || fade(height) > 0.01 else { continue }
            let open = shape.textRight.map { Self.smooth(Self.clamp((x - $0) / Self.opening)) } ?? 1
            var rail = 0.0
            for y in stride(from: 4.0, to: height, by: Self.rowStep) {
                let edge = fade(y)
                let spatial = Self.mix(Self.wake(y), 1, open)
                guard spatial > 0.01, edge > 0.01 else { continue }
                var value = 0.0
                for wisp in wisps {
                    let dx = x - wisp.x
                    guard abs(dx) < 150 else { continue }
                    let dy = y - wisp.centerY
                    let growth = (1 + Self.clamp(wisp.x / (110 * shape.scale)) * 0.7) * 1.1
                    let envelope = Self.clamp(wisp.age * 4) * Self.clamp((wisp.life - wisp.age) * 2)
                    let grain = Self.noise(dx / 17, y / 13 + wisp.age * 0.35, wisp.seed)
                    let qx = dx / (19 * growth), qy = (dy + sin(dx * 0.10 + wisp.phase) * 5) / (7 * growth)
                    value = max(value, exp(-0.7 * (qx * qx + qy * qy)) * (0.45 + 0.8 * grain) * envelope * 1.2)
                }
                value = Self.clamp(value) * edge
                if y >= 34 { rail = max(rail, value) }
                let shown = value * spatial
                guard shown >= 0.08 else { continue }
                let index = max(1, Int(shown * Double(Self.ramp.count - 1)))
                context.opacity = (0.24 + 0.38 * shown) * edge * spatial
                context.draw(glyphs[index], at: CGPoint(x: x, y: y), anchor: .center)
            }
            // The hairline along the bottom, as bright as the smoke above it.
            context.opacity = (0.08 + 0.62 * rail) * fade(height - 1)
            context.fill(
                Path(CGRect(x: x - Self.columnStep / 2, y: height - 1.5, width: Self.columnStep + 0.5, height: 1.5)),
                with: .color(ink))
        }
    }

    /// Under the words: nothing above 18 points, all of it below 34.
    private static func wake(_ y: Double) -> Double {
        if y <= 18 { return 0 }
        if y >= 34 { return 1 }
        return pow(smooth((y - 18) / 16), 1.8)
    }

    private static func clamp(_ value: Double) -> Double { max(0, min(1, value)) }
    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    private static func hash(_ x: Double, _ y: Double, _ seed: Double) -> Double {
        let value = sin(x * 127.1 + y * 311.7 + seed * 74.7) * 43758.5453
        return value - value.rounded(.down)
    }

    /// Smooth value noise, 0...1.
    private static func noise(_ x: Double, _ y: Double, _ seed: Double) -> Double {
        let xi = x.rounded(.down), yi = y.rounded(.down)
        let u = smooth(x - xi), v = smooth(y - yi)
        let top = mix(hash(xi, yi, seed), hash(xi + 1, yi, seed), u)
        let bottom = mix(hash(xi, yi + 1, seed), hash(xi + 1, yi + 1, seed), u)
        return mix(top, bottom, v)
    }
}
#endif
