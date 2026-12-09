#if os(macOS)
import AppKit
import CoreText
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
                          ink: tint ?? OrcaSmokeSim.defaultNSInk)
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
    let ink: NSColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OrcaSmokeRepresentable(
            working: working,
            size: size,
            textRight: textRight,
            ink: ink,
            reduceMotion: reduceMotion)
            .frame(width: size.width, height: size.height)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One shared 15 Hz clock for every working smoke row, instead of a SwiftUI
/// `TimelineView` per row. Stops its timer when no row is active.
@MainActor
private final class OrcaSmokeClock {
    static let shared = OrcaSmokeClock()

    private let views = NSHashTable<OrcaSmokeNSView>.weakObjects()
    private var timer: Timer?
    private var tickCount: UInt64 = 0

    func add(_ view: OrcaSmokeNSView) {
        views.add(view)
        startIfNeeded()
    }

    func remove(_ view: OrcaSmokeNSView) {
        views.remove(view)
        stopIfEmpty()
    }

    private func startIfNeeded() {
        guard timer == nil, views.count > 0 else { return }
        let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopIfEmpty() {
        if views.count == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        guard !NSApp.isHidden else { return }
        let all = views.allObjects
        if all.isEmpty {
            stopIfEmpty()
            return
        }
        tickCount &+= 1
        let now = CACurrentMediaTime()
        for view in all {
            view.clockTick(now: now, tickCount: tickCount)
        }
        stopIfEmpty()
    }
}

/// Pre-rendered 2x glyph bitmaps per ink color, shared across all rows so
/// drawing a glyph is a bitmap blit instead of CoreText shaping per cell.
@MainActor
private final class OrcaSmokeGlyphCache {
    static let shared = OrcaSmokeGlyphCache()

    struct Palette {
        /// Index 0 is unused (space); indices 1..<ramp.count hold the glyphs.
        let images: [CGImage?]
        let glyphSize: CGSize
        let color: CGColor
    }

    private static let ramp = Array(" ·.:;-=+#").map(String.init)
    private static let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
    private static let glyphBox = CGSize(width: 8, height: 12)
    private static let maxPalettes = 32

    private var palettes: [UInt64: Palette] = [:]

    func palette(for ink: NSColor, backingScale: CGFloat) -> Palette {
        let scale: CGFloat = backingScale > 1.5 ? 2.0 : 1.0
        let srgb = ink.usingColorSpace(.sRGB) ?? OrcaSmokeSim.defaultNSInk
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        let rq = UInt64((max(0, min(1, r)) * 255).rounded())
        let gq = UInt64((max(0, min(1, g)) * 255).rounded())
        let bq = UInt64((max(0, min(1, b)) * 255).rounded())
        let aq = UInt64((max(0, min(1, a)) * 255).rounded())
        let sq: UInt64 = scale > 1.5 ? 2 : 1
        let key = (sq << 32) | (rq << 24) | (gq << 16) | (bq << 8) | aq

        if let cached = palettes[key] { return cached }
        if palettes.count >= Self.maxPalettes { palettes.removeAll(keepingCapacity: true) }

        let cgColor = CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            components: [r, g, b, a]) ?? srgb.cgColor
        let images = Self.ramp.enumerated().map { index, glyph -> CGImage? in
            guard index > 0 else { return nil }
            return Self.renderGlyph(glyph, color: cgColor, scale: scale)
        }
        let palette = Palette(images: images, glyphSize: Self.glyphBox, color: cgColor)
        palettes[key] = palette
        return palette
    }

    /// Renders `glyph` vertically flipped so `CGContext.draw(_:in:)` in a
    /// flipped `NSView` blits it right-side-up with zero per-glyph transforms.
    private static func renderGlyph(_ glyph: String, color: CGColor, scale: CGFloat) -> CGImage? {
        let pxW = Int(glyphBox.width * scale)
        let pxH = Int(glyphBox.height * scale)
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: glyph, attributes: attrs))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let drawX = (glyphBox.width - width) * 0.5
        let drawY = (glyphBox.height - (ascent + descent)) * 0.5 + descent
        ctx.textPosition = CGPoint(x: drawX, y: drawY)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }
}

private struct OrcaSmokeRepresentable: NSViewRepresentable {
    let working: Bool
    let size: CGSize
    let textRight: CGFloat?
    let ink: NSColor
    let reduceMotion: Bool

    func makeNSView(context: Context) -> OrcaSmokeNSView {
        let view = OrcaSmokeNSView()
        view.configure(working: working, size: size, textRight: textRight, ink: ink, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ view: OrcaSmokeNSView, context: Context) {
        view.configure(working: working, size: size, textRight: textRight, ink: ink, reduceMotion: reduceMotion)
    }
}

@MainActor
private final class OrcaSmokeNSView: NSView {
    private let sim = OrcaSmokeSim()
    private var shape = OrcaSmokeSim.Shape(size: .zero, textRight: nil)
    private var ink: NSColor = OrcaSmokeSim.defaultNSInk
    private var working = false
    private var reduceMotion = false
    private var hasWarmedInitial = false
    private var hasConfigured = false
    private var registered = false
    private var clearedForTinyZoom = false
    private lazy var phaseOffset: UInt64 = UInt64(bitPattern: Int64(ObjectIdentifier(self).hashValue)) % 3

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Idle rows are hidden, so they hold no backing store.
        isHidden = true
    }

    /// Shown while it works or has wisps in the air; hidden and emptied
    /// otherwise, so hundreds of idle rows cost no memory.
    private func updateShown() {
        let shown = working || !sim.isEmpty
        guard shown == isHidden else { return }
        isHidden = !shown
        if !shown { layer?.contents = nil }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopClock()
        } else {
            syncClock()
        }
    }

    func configure(working: Bool, size: CGSize, textRight: CGFloat?, ink: NSColor, reduceMotion: Bool) {
        let nextShape = OrcaSmokeSim.Shape(size: size, textRight: textRight)
        let shapeChanged = nextShape != shape
        let inkChanged = ink != self.ink
        let motionChanged = reduceMotion != self.reduceMotion
        let wasWorking = self.working

        shape = nextShape
        self.ink = ink
        self.reduceMotion = reduceMotion
        self.working = working
        defer { updateShown() }

        if !hasConfigured {
            hasConfigured = true
            if working && size.width > 1 && size.height > 1 {
                sim.warm(shape)
                hasWarmedInitial = true
            }
            if reduceMotion {
                if working { needsDisplay = true }
            } else if working {
                syncClock()
                needsDisplay = true
            }
            return
        }

        // Deferred initial warm if first configure saw a zero-sized GeometryReader.
        if working && !hasWarmedInitial && !wasWorking {
            hasWarmedInitial = true
        } else if working && !hasWarmedInitial && size.width > 1 && size.height > 1 && sim.isEmpty {
            sim.warm(shape)
            hasWarmedInitial = true
        }

        if motionChanged {
            if reduceMotion {
                stopClock()
                if working {
                    if sim.isEmpty && size.width > 1 && size.height > 1 { sim.warm(shape) }
                } else {
                    sim.clear()
                }
                needsDisplay = true
            } else {
                syncClock()
            }
            return
        }

        if working && !wasWorking {
            if reduceMotion {
                if sim.isEmpty && size.width > 1 && size.height > 1 { sim.warm(shape) }
                needsDisplay = true
            } else {
                syncClock()
            }
        } else if !working && wasWorking {
            if reduceMotion || !isVisibleOnScreen {
                sim.clear()
                stopClock()
                needsDisplay = true
            } else {
                // Keep ticking until remaining wisps drift out.
                syncClock()
            }
        } else if (shapeChanged || inkChanged) && !sim.isEmpty {
            needsDisplay = true
        }
    }

    private var isVisibleOnScreen: Bool {
        guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return false }
        guard !isHiddenOrHasHiddenAncestor else { return false }
        guard bounds.width > 1, bounds.height > 1 else { return false }
        return !visibleRect.isEmpty
    }

    private func syncClock() {
        guard window != nil, !reduceMotion, working || !sim.isEmpty else {
            stopClock()
            return
        }
        if !registered {
            registered = true
            OrcaSmokeClock.shared.add(self)
        }
    }

    private func stopClock() {
        if registered {
            registered = false
            OrcaSmokeClock.shared.remove(self)
        }
        updateShown()
    }

    func clockTick(now: Double, tickCount: UInt64) {
        if !isVisibleOnScreen {
            if !working {
                sim.clear()
                stopClock()
            }
            return
        }

        let zoom = enclosingScrollView?.magnification ?? 1
        // Below 0.22 zoom a 46 pt row is under 10 px tall and 9 pt glyphs are subpixel.
        if zoom < 0.22 {
            if !working {
                sim.clear()
                stopClock()
            }
            if !clearedForTinyZoom {
                clearedForTinyZoom = true
                needsDisplay = true
            }
            return
        }
        clearedForTinyZoom = false

        // Zoomed-out overview: tick at 5 Hz (every 3rd shared tick, staggered per view).
        if zoom < 0.55 && (tickCount &+ phaseOffset) % 3 != 0 {
            return
        }

        sim.step(to: now, emitting: working, shape)
        needsDisplay = true
        if !working && sim.isEmpty {
            stopClock()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !clearedForTinyZoom, !sim.isEmpty else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        let palette = OrcaSmokeGlyphCache.shared.palette(for: ink, backingScale: scale)
        sim.draw(in: ctx, shape, palette: palette)
    }
}

/// The smoke's wisps and how they draw, ported from the design's
/// `step`, `draw`, `wakeMask` and `noise`.
final class OrcaSmokeSim {
    /// The row it fills: wider rows get faster, longer-lived, more frequent
    /// wisps, so they cross it as they cross a 140 point patch.
    struct Shape: Equatable {
        let width: Double
        let height: Double
        let textRight: Double?
        let scale: Double
        let root: Double
        let maxActiveX: Double

        init(size: CGSize, textRight: CGFloat?) {
            width = max(1, Double(size.width))
            height = max(1, Double(size.height))
            // The design pads the words' box by 4 points.
            let paddedRight = textRight.map { Double($0) + 4 }
            self.textRight = paddedRight
            scale = width / 140
            root = scale.squareRoot()
            if let right = paddedRight {
                maxActiveX = min(width, right + OrcaSmokeSim.reach + (height * 0.5) * OrcaSmokeSim.lean)
            } else {
                maxActiveX = width
            }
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
        let seed: UInt32
        var centerY = 0.0
    }

    private struct PreparedWisp {
        let x: Double
        let centerY: Double
        let phase: Double
        let invQx: Double
        let invQy: Double
        let maxDx: Double
        let amp: Double
        let noiseYOffset: Double
        let seed: UInt32
    }

    private struct ColumnWisp {
        let centerY: Double
        let wobble: Double
        let invQy: Double
        let qx2: Double
        let amp: Double
        let noiseYOffset: Double
        let nxi: Int
        let nu: Double
        let seed: UInt32
    }

    /// Outside every zone: the title's off-white.
    static let defaultNSInk = NSColor(srgbRed: 232.0 / 255, green: 226.0 / 255, blue: 242.0 / 255, alpha: 1)

    private static let rampCount = 9
    private static let columnStep = 6.0, rowStep = 6.5
    /// How far the smoke takes to open past the words, and to fade at its end.
    private static let opening = 28.0
    private static let invOpening = 1.0 / 28.0
    /// Where the fade ends past the words, at mid height; it leans with the
    /// opening, further right near the top.
    private static let reach = 150.0, lean = 0.82
    private static let maxWisps = 48
    /// Beyond qx^2 + qy^2 >= 4.2, exp(-0.7 * q2) * 1.25 * 1.2 < 0.08 (below draw threshold).
    private static let q2Cutoff = 4.2

    private var wisps: [Wisp] = []
    private var prepared: [PreparedWisp] = []
    private var columnWisps: [ColumnWisp] = []
    private var rowY: [Double] = []
    private var rowWake: [Double] = []
    private var cachedHeight = -1.0
    private var untilNext = 0.0
    private var lastTime: Double?

    var isEmpty: Bool { wisps.isEmpty }

    func clear() {
        wisps.removeAll(keepingCapacity: false)
        prepared.removeAll(keepingCapacity: false)
        columnWisps.removeAll(keepingCapacity: false)
        lastTime = nil
    }

    /// Runs it ahead, as if it had been working a while.
    func warm(_ shape: Shape) {
        let steps = min(140, Int(55 * shape.root))
        for _ in 0..<steps { advance(1.0 / 15, emitting: true, shape) }
    }

    func step(to now: Double, emitting: Bool, _ shape: Shape) {
        let elapsed = lastTime.map { now - $0 } ?? (1.0 / 15.0)
        lastTime = now
        advance(min(0.15, max(0, elapsed)), emitting: emitting, shape)
    }

    private func advance(_ dt: Double, emitting: Bool, _ shape: Shape) {
        if emitting {
            untilNext -= dt
            if untilNext <= 0 {
                if wisps.count < Self.maxWisps {
                    // Most wisps start low, in the band under the words.
                    let y: Double = .random(in: 0..<1) < 0.6 ? 34 + .random(in: 0..<10) : 12 + .random(in: 0..<24)
                    wisps.append(Wisp(
                        x: -10 - Double.random(in: 0..<12), y: y, speed: (24 + Double.random(in: 0..<29)) * shape.root,
                        phase: Double.random(in: 0..<6.28), life: (3.5 + Double.random(in: 0..<2)) * shape.root,
                        amplitude: (4 + Double.random(in: 0..<9)) * 0.85, seed: UInt32.random(in: 1...UInt32.max)))
                }
                untilNext = (0.18 + Double.random(in: 0..<0.28)) / shape.root
            }
        }
        let invScale180 = 1.0 / (180.0 * shape.scale)
        let cullX = shape.maxActiveX + 75.0
        var write = 0
        for read in 0..<wisps.count {
            var w = wisps[read]
            w.age += dt
            w.x += w.speed * dt
            if w.x >= cullX || w.age >= w.life { continue }
            w.centerY = w.y + sin(w.phase + w.age * 1.5) * w.amplitude * (0.5 + w.x * invScale180)
            wisps[write] = w
            write += 1
        }
        if write < wisps.count {
            wisps.removeSubrange(write..<wisps.count)
        }
    }

    private func ensureRows(height: Double) {
        guard height != cachedHeight else { return }
        cachedHeight = height
        rowY.removeAll(keepingCapacity: true)
        rowWake.removeAll(keepingCapacity: true)
        var y = 4.0
        while y < height {
            rowY.append(y)
            rowWake.append(Self.wake(y))
            y += Self.rowStep
        }
    }

    @MainActor
    fileprivate func draw(in context: CGContext, _ shape: Shape, palette: OrcaSmokeGlyphCache.Palette) {
        guard !wisps.isEmpty else { return }
        let width = shape.width, height = shape.height
        ensureRows(height: height)

        prepared.removeAll(keepingCapacity: true)
        let invScale110 = 1.0 / (110.0 * shape.scale)
        for w in wisps {
            let env = Self.clamp(w.age * 4.0) * Self.clamp((w.life - w.age) * 2.0)
            guard env > 0.01 else { continue }
            let growth = (1.0 + Self.clamp(w.x * invScale110) * 0.7) * 1.1
            let qxScale = 19.0 * growth
            let qyScale = 7.0 * growth
            prepared.append(PreparedWisp(
                x: w.x,
                centerY: w.centerY,
                phase: w.phase,
                invQx: 1.0 / qxScale,
                invQy: 1.0 / qyScale,
                maxDx: 2.05 * qxScale,
                amp: env * 1.2,
                noiseYOffset: w.age * 0.35,
                seed: w.seed))
        }
        guard !prepared.isEmpty else { return }

        let invColFade = 1.0 / (58.0 * shape.root)
        let halfH = height * 0.5
        let textRight = shape.textRight
        let maxX = shape.maxActiveX
        let rowCount = rowY.count
        let glyphW = palette.glyphSize.width
        let glyphH = palette.glyphSize.height
        let halfGlyphW = glyphW * 0.5
        let halfGlyphH = glyphH * 0.5
        let images = palette.images
        let rampMax = Double(Self.rampCount - 1)

        context.saveGState()
        context.setFillColor(palette.color)

        var x = 3.0
        while x < maxX {
            let column = Self.clamp((width - x) * invColFade)
            let open: Double
            if let right = textRight {
                open = Self.smooth(Self.clamp((x - right) * Self.invOpening))
            } else {
                open = 1.0
            }

            columnWisps.removeAll(keepingCapacity: true)
            for w in prepared {
                let dx = x - w.x
                if abs(dx) >= w.maxDx { continue }
                let qx = dx * w.invQx
                let qx2 = qx * qx
                if qx2 >= Self.q2Cutoff { continue }
                let nx = dx * (1.0 / 17.0)
                let nxiD = nx.rounded(.down)
                let nu = Self.smooth(nx - nxiD)
                columnWisps.append(ColumnWisp(
                    centerY: w.centerY,
                    wobble: sin(dx * 0.10 + w.phase) * 5.0,
                    invQy: w.invQy,
                    qx2: qx2,
                    amp: w.amp,
                    noiseYOffset: w.noiseYOffset,
                    nxi: Int(nxiD),
                    nu: nu,
                    seed: w.seed))
            }

            var rail = 0.0
            if !columnWisps.isEmpty {
                for ri in 0..<rowCount {
                    let y = rowY[ri]
                    let spatial = Self.mix(rowWake[ri], 1.0, open)
                    if spatial <= 0.01 { continue }
                    let edge: Double
                    if let right = textRight {
                        let end = right + Self.reach + (halfH - y) * Self.lean
                        edge = min(column, Self.smooth(Self.clamp((end - x) * Self.invOpening)))
                    } else {
                        edge = column
                    }
                    if edge <= 0.01 { continue }

                    var value = 0.0
                    for cw in columnWisps {
                        let qy = (y - cw.centerY + cw.wobble) * cw.invQy
                        let q2 = cw.qx2 + qy * qy
                        if q2 >= Self.q2Cutoff { continue }
                        let upper = exp(-0.7 * q2) * cw.amp
                        if upper * 1.25 <= value { continue }
                        let ny = y * (1.0 / 13.0) + cw.noiseYOffset
                        let grain = Self.noise(nxi: cw.nxi, nu: cw.nu, ny: ny, seed: cw.seed)
                        let v = upper * (0.45 + 0.8 * grain)
                        if v > value { value = v }
                    }
                    value = Self.clamp(value) * edge
                    if y >= 34.0 && value > rail { rail = value }
                    let shown = value * spatial
                    if shown < 0.08 { continue }
                    let index = max(1, min(Self.rampCount - 1, Int(shown * rampMax)))
                    if let image = images[index] {
                        context.setAlpha((0.24 + 0.38 * shown) * edge * spatial)
                        context.draw(image, in: CGRect(x: x - halfGlyphW, y: y - halfGlyphH, width: glyphW, height: glyphH))
                    }
                }
            }

            // The hairline along the bottom, as bright as the smoke above it.
            let railFade: Double
            if let right = textRight {
                let end = right + Self.reach + (halfH - (height - 1.0)) * Self.lean
                railFade = min(column, Self.smooth(Self.clamp((end - x) * Self.invOpening)))
            } else {
                railFade = column
            }
            if railFade > 0.01 {
                context.setAlpha((0.08 + 0.62 * rail) * railFade)
                context.fill(CGRect(x: x - Self.columnStep * 0.5, y: height - 1.5, width: Self.columnStep + 0.5, height: 1.5))
            }
            x += Self.columnStep
        }

        context.restoreGState()
    }

    /// Under the words: nothing above 18 points, all of it below 34.
    private static func wake(_ y: Double) -> Double {
        if y <= 18 { return 0 }
        if y >= 34 { return 1 }
        return pow(smooth((y - 18) / 16), 1.8)
    }

    @inline(__always) private static func clamp(_ value: Double) -> Double { max(0, min(1, value)) }
    @inline(__always) private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    @inline(__always) private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    @inline(__always)
    private static func hash(_ xi: Int, _ yi: Int, _ seed: UInt32) -> Double {
        var h = UInt32(truncatingIfNeeded: xi) &* 374761393
        h &+= UInt32(truncatingIfNeeded: yi) &* 668265263
        h ^= seed &* 2246822519
        h = (h ^ (h >> 13)) &* 1274126177
        h ^= h >> 16
        return Double(h) * (1.0 / 4294967296.0)
    }

    /// Smooth value noise, 0...1.
    @inline(__always)
    private static func noise(nxi: Int, nu: Double, ny: Double, seed: UInt32) -> Double {
        let nyiD = ny.rounded(.down)
        let nyi = Int(nyiD)
        let v = smooth(ny - nyiD)
        let top = mix(hash(nxi, nyi, seed), hash(nxi + 1, nyi, seed), nu)
        let bottom = mix(hash(nxi, nyi + 1, seed), hash(nxi + 1, nyi + 1, seed), nu)
        return mix(top, bottom, v)
    }
}
#endif
