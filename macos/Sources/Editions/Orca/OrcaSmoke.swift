#if os(macOS)
import SwiftUI

/// A working row's background (the Quiet Precision design's Advected
/// Smoke): wisps of ASCII drift in from the left, wobble, swell and thin
/// out before the right edge of a 140 by 46 point patch. When the work
/// ends no new wisp starts, and the ones in the air drift out.
struct OrcaSmoke: View {
    let working: Bool
    @State private var sim = OrcaSmokeSim()
    /// Drawing: while working, and until the last wisp is gone.
    @State private var live = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 140, height: 46)

    var body: some View {
        Group {
            if reduceMotion {
                // No motion: one still frame while it works.
                if working { Canvas { context, _ in sim.draw(&context) } }
            } else if live {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { timeline in
                    Canvas { context, _ in
                        sim.step(to: timeline.date, emitting: working)
                        sim.draw(&context)
                    }
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            // Already working when it appears: mid-drift, not an empty start.
            if working {
                sim.warm()
                live = true
            }
        }
        .onChange(of: working) { _, now in
            if now {
                live = true
            } else {
                Task { @MainActor in
                    // The longest a wisp lives.
                    try? await Task.sleep(for: .seconds(OrcaSmokeSim.longestLife + 0.5))
                    if !working { live = false }
                }
            }
        }
    }
}

/// The smoke's wisps and how they draw, ported from the design's
/// `makeState`, `emit`, `render`, `noise` and `ink`.
final class OrcaSmokeSim {
    static let longestLife = 5.5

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

    private static let ramp = Array(" ·.:;-=+#").map(String.init)
    private static let width = Double(OrcaSmoke.size.width), height = Double(OrcaSmoke.size.height)

    private var wisps: [Wisp] = []
    private var untilNext = 0.0
    private var last: Date?

    /// Runs it ahead, as if it had been working a while.
    func warm() {
        for _ in 0..<55 { advance(1.0 / 15, emitting: true) }
    }

    func step(to date: Date, emitting: Bool) {
        let elapsed = last.map { date.timeIntervalSince($0) } ?? 0
        last = date
        advance(min(0.15, max(0, elapsed)), emitting: emitting)
    }

    private func advance(_ dt: Double, emitting: Bool) {
        if emitting {
            untilNext -= dt
            if untilNext <= 0 {
                wisps.append(Wisp(
                    x: -10 - .random(in: 0..<12), y: 8 + .random(in: 0..<30), speed: 24 + .random(in: 0..<29),
                    phase: .random(in: 0..<6.28), life: 3.5 + .random(in: 0..<2), amplitude: 4 + .random(in: 0..<9),
                    seed: .random(in: 0..<1000)))
                untilNext = 0.35 + .random(in: 0..<0.5)
            }
        }
        for index in wisps.indices {
            wisps[index].age += dt
            wisps[index].x += wisps[index].speed * dt
            let wisp = wisps[index]
            wisps[index].centerY = wisp.y + sin(wisp.phase + wisp.age * 1.5) * wisp.amplitude * (0.5 + wisp.x / 180)
        }
        wisps.removeAll { $0.x >= 185 || $0.age >= $0.life }
    }

    func draw(_ context: inout GraphicsContext) {
        guard !wisps.isEmpty else { return }
        let ink = Color(white: 215.0 / 255)
        let glyphs = Self.ramp.map { context.resolve(Text($0).font(.system(size: 9, design: .monospaced)).foregroundStyle(ink)) }
        for x in stride(from: 3.0, to: Self.width, by: 6) {
            let edge = Self.clamp((Self.width - x) / 65)
            for y in stride(from: 4.0, to: Self.height, by: 8) {
                var value = 0.0
                for wisp in wisps {
                    let dx = x - wisp.x, dy = y - wisp.centerY
                    let growth = 1 + Self.clamp(wisp.x / 110) * 0.7
                    let envelope = Self.clamp(wisp.age * 4) * Self.clamp((wisp.life - wisp.age) * 2)
                    let grain = Self.noise(dx / 17, y / 13 + wisp.age * 0.35, wisp.seed)
                    let qx = dx / (19 * growth), qy = (dy + sin(dx * 0.10 + wisp.phase) * 5) / (7 * growth)
                    value = max(value, exp(-0.7 * (qx * qx + qy * qy)) * (0.45 + 0.8 * grain) * envelope)
                }
                value = Self.clamp(value) * edge
                guard value >= 0.12 else { continue }
                let index = max(1, Int(value * Double(Self.ramp.count - 1)))
                context.opacity = (0.10 + 0.30 * value) * edge
                context.draw(glyphs[index], at: CGPoint(x: x, y: y), anchor: .center)
            }
        }
    }

    private static func clamp(_ value: Double) -> Double { max(0, min(1, value)) }

    private static func hash(_ x: Double, _ y: Double, _ seed: Double) -> Double {
        let value = sin(x * 127.1 + y * 311.7 + seed * 74.7) * 43758.5453
        return value - value.rounded(.down)
    }

    /// Smooth value noise, 0...1.
    private static func noise(_ x: Double, _ y: Double, _ seed: Double) -> Double {
        let xi = x.rounded(.down), yi = y.rounded(.down)
        var u = x - xi, v = y - yi
        u = u * u * (3 - 2 * u)
        v = v * v * (3 - 2 * v)
        let top = hash(xi, yi, seed) + (hash(xi + 1, yi, seed) - hash(xi, yi, seed)) * u
        let bottom = hash(xi, yi + 1, seed) + (hash(xi + 1, yi + 1, seed) - hash(xi, yi + 1, seed)) * u
        return top + (bottom - top) * v
    }
}
#endif
