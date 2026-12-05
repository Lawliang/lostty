#if os(macOS)
import AppKit

/// Orca: the tier badges' drawings, in units about 60 wide round (0, 0),
/// y down: the jewelled crown and the peasant's wool cap. Each hangs on the
/// card's top-right corner the same way, tipped, its band or brim on it.
enum OrcaBadgeArt {
    /// From the corner to the drawing's middle, and its tilt, in degrees.
    static let perch = CGPoint(x: -12, y: -12)
    static let tilt: CGFloat = 22

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static let gold = NSGradient(colors: [rgb(0xFFE08A), rgb(0xF7C238), rgb(0xC9921A)],
                                         atLocations: [0, 0.55, 1], colorSpace: .sRGB)
    private static let wool = NSGradient(starting: rgb(0xA5835F), ending: rgb(0x6F533B))

    /// Draws `tier` in the current context, already moved to the drawing's
    /// middle and turned.
    static func draw(_ tier: OrcaTier) {
        switch tier {
        case .royal: crown()
        case .peasant: woolCap()
        }
    }

    private static func fill(_ path: NSBezierPath, _ gradient: NSGradient?, angle: CGFloat = 90) {
        gradient?.draw(in: path, angle: angle)
    }

    private static func fill(_ path: NSBezierPath, _ color: NSColor) {
        color.setFill()
        path.fill()
    }

    private static func stroke(_ path: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
        color.setStroke()
        path.lineWidth = width
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.stroke()
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    private static func crown() {
        let edge = rgb(0xC9921A)
        let body = path("M-26 12 L-30 -12 L-15 -2 L-7 -18 L0 -6 L7 -18 L15 -2 L30 -12 L26 12 Z")
        fill(body, gold)
        stroke(body, edge, 1.4)
        let band = NSBezierPath(roundedRect: CGRect(x: -27, y: 10, width: 54, height: 10), xRadius: 3, yRadius: 3)
        fill(band, gold)
        stroke(band, edge, 1.4)
        fill(circle(0, 15, 3.4), rgb(0xE0463C))
        for x: CGFloat in [-15, 15] { fill(circle(x, 15, 2.6), rgb(0x3F7BE0)) }
        for (x, y): (CGFloat, CGFloat) in [(-30, -13), (-7, -19), (7, -19), (30, -13)] { fill(circle(x, y, 3), rgb(0xFFE08A)) }
    }

    /// Centred, its brim's bottom level with the crown's band.
    private static func woolCap() {
        fill(path("M-28 12 C-30 -8 -16 -22 2 -20 C16 -18 26 -6 30 8 C32 16 26 20 22 14 C18 6 14 0 8 -2 C12 6 14 12 14 12 Z"),
             wool, angle: 45)
        fill(path("M-30 10 Q-4 18 16 12 L16 18 Q-4 24 -30 16 Z"), rgb(0x5A412D))
    }

    /// An SVG path of absolute M, L, H, V, Q, C and Z commands.
    static func path(_ svg: String) -> NSBezierPath {
        let path = NSBezierPath()
        var numbers: [CGFloat] = []
        var command: Character = " "
        var current = CGPoint.zero
        func flush() {
            var n = numbers[...]
            func take() -> CGFloat? { n.isEmpty ? nil : n.removeFirst() }
            func point() -> CGPoint? {
                guard let x = take(), let y = take() else { return nil }
                return CGPoint(x: x, y: y)
            }
            switch command {
            case "M":
                if let p = point() { path.move(to: p); current = p }
                while let p = point() { path.line(to: p); current = p }
            case "L": while let p = point() { path.line(to: p); current = p }
            case "H": while let x = take() { current.x = x; path.line(to: current) }
            case "V": while let y = take() { current.y = y; path.line(to: current) }
            case "C":
                while let c1 = point(), let c2 = point(), let p = point() {
                    path.curve(to: p, controlPoint1: c1, controlPoint2: c2)
                    current = p
                }
            case "Q":
                while let c = point(), let p = point() {
                    let c1 = CGPoint(x: current.x + (c.x - current.x) * 2 / 3, y: current.y + (c.y - current.y) * 2 / 3)
                    let c2 = CGPoint(x: p.x + (c.x - p.x) * 2 / 3, y: p.y + (c.y - p.y) * 2 / 3)
                    path.curve(to: p, controlPoint1: c1, controlPoint2: c2)
                    current = p
                }
            case "Z": path.close()
            default: break
            }
            numbers = []
        }
        var token = ""
        for char in svg + " " {
            if char.isLetter {
                if let value = Double(token) { numbers.append(CGFloat(value)) }
                token = ""
                flush()
                command = char
                if char == "Z" { flush() }
            } else if char == " " || char == "," {
                if let value = Double(token) { numbers.append(CGFloat(value)) }
                token = ""
            } else if char == "-", !token.isEmpty {
                if let value = Double(token) { numbers.append(CGFloat(value)) }
                token = "-"
            } else {
                token.append(char)
            }
        }
        if let value = Double(token) { numbers.append(CGFloat(value)) }
        flush()
        return path
    }
}
#endif
