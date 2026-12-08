#if os(macOS)
import Foundation
import SwiftUI

/// Orca: what the bottom bar can show (the Quiet Precision design).
enum OrcaBarModule: String, Codable, CaseIterable, Identifiable {
    case usage, model, wand, context, cpu, ram

    var id: String { rawValue }

    var name: String {
        switch self {
        case .usage: "Usage"
        case .model: "Model selector"
        case .wand: "Prompt wand"
        case .context: "Context window"
        case .cpu: "CPU"
        case .ram: "RAM"
        }
    }
}

/// The bar's modules in its two lanes. The left lane reads from the left
/// edge in; the right lane's order is from the right edge in, so both
/// lists run outside to inside. A module is in at most one lane.
struct OrcaBarGroups: Codable, Equatable {
    enum Lane: String, Codable, CaseIterable {
        case left, right
    }

    var left: [OrcaBarModule] = [.usage, .model, .wand]
    var right: [OrcaBarModule] = []

    subscript(lane: Lane) -> [OrcaBarModule] {
        get { lane == .left ? left : right }
        set { if lane == .left { left = newValue } else { right = newValue } }
    }

    var installed: [OrcaBarModule] { left + right }
    var available: [OrcaBarModule] { OrcaBarModule.allCases.filter { !installed.contains($0) } }

    mutating func remove(_ module: OrcaBarModule) {
        left.removeAll { $0 == module }
        right.removeAll { $0 == module }
    }

    /// Puts `module` in `lane` before the `index`th of its other modules,
    /// taking it out of wherever it was.
    mutating func place(_ module: OrcaBarModule, in lane: Lane, at index: Int) {
        remove(module)
        self[lane].insert(module, at: min(max(0, index), self[lane].count))
    }

    /// A saved file's groups with any module listed twice kept once.
    func deduped() -> OrcaBarGroups {
        var seen = Set<OrcaBarModule>()
        var out = OrcaBarGroups(left: [], right: [])
        for lane in Lane.allCases { out[lane] = self[lane].filter { seen.insert($0).inserted } }
        return out
    }

    /// Where a drag at `x` goes among a lane's modules, by their midpoints
    /// in the lane's own order: before the first whose middle the pointer
    /// hasn't passed. The right lane runs right to left.
    static func insertionIndex(x: CGFloat, midpoints: [CGFloat], reversed: Bool) -> Int {
        midpoints.firstIndex { reversed ? x > $0 : x < $0 } ?? midpoints.count
    }

    /// The lanes' widths in a bar with `available` room: their own, until
    /// they would meet; then they share the room less a 4 point seam, each
    /// taking what the other leaves, and scroll.
    static func widths(left: CGFloat, right: CGFloat, available: CGFloat) -> (left: CGFloat, right: CGFloat, crowded: Bool) {
        guard left + right > available - 4 else { return (left, right, false) }
        let space = max(0, available - 4)
        let leftWidth = min(left, max(space - right, space / 2))
        return (leftWidth, min(right, space - leftWidth), true)
    }
}

/// The owner's bar, the same on every card, kept in `bar.json`.
@MainActor
final class OrcaBarStore: ObservableObject {
    static let shared = OrcaBarStore(url: OrcaData.folder.appendingPathComponent("bar.json"))

    private let url: URL
    @Published private(set) var groups: OrcaBarGroups

    init(url: URL) {
        self.url = url
        groups = ((try? JSONDecoder().decode(OrcaBarGroups.self, from: Data(contentsOf: url))) ?? OrcaBarGroups()).deduped()
    }

    func update(_ edit: (inout OrcaBarGroups) -> Void) {
        var next = groups
        edit(&next)
        guard next != groups else { return }
        groups = next
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(groups).write(to: url, options: .atomic)
    }
}

/// Draws the design's SVG path data: move, line, curve, arc and close
/// commands, absolute or relative.
enum OrcaSVG {
    static func path(_ data: String) -> Path {
        var path = Path()
        let tokens = tokenize(data)
        var index = 0
        var command: Character = "M"
        var current = CGPoint.zero, start = CGPoint.zero

        func number() -> Double {
            defer { index += 1 }
            if index < tokens.count, case .number(let value) = tokens[index] { return value }
            return 0
        }
        func point(_ relative: Bool) -> CGPoint {
            let x = number(), y = number()
            return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
        }

        while index < tokens.count {
            if case .command(let next) = tokens[index] {
                command = next
                index += 1
            }
            let relative = command.isLowercase
            switch command.lowercased() {
            case "m":
                current = point(relative)
                start = current
                path.move(to: current)
                command = relative ? "l" : "L"
            case "l":
                current = point(relative)
                path.addLine(to: current)
            case "h":
                let x = number()
                current.x = relative ? current.x + x : x
                path.addLine(to: current)
            case "v":
                let y = number()
                current.y = relative ? current.y + y : y
                path.addLine(to: current)
            case "c":
                let first = point(relative), second = point(relative), end = point(relative)
                path.addCurve(to: end, control1: first, control2: second)
                current = end
            case "a":
                let rx = number(), ry = number(), rotation = number()
                let large = number() != 0, sweep = number() != 0
                let end = point(relative)
                arc(&path, from: current, to: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = end
            case "z":
                path.closeSubpath()
                current = start
                if index < tokens.count, case .number = tokens[index] { index += 1 }
            default:
                index += 1
            }
        }
        return path
    }

    private enum Token {
        case command(Character)
        case number(Double)
    }

    private static func tokenize(_ data: String) -> [Token] {
        var tokens: [Token] = []
        var digits = ""
        func flush() {
            if let value = Double(digits) { tokens.append(.number(value)) }
            digits = ""
        }
        for character in data {
            if character.isNumber {
                digits.append(character)
            } else if character == "." {
                // A second point starts the next number: ".75.75".
                if digits.contains(".") { flush() }
                digits.append(character)
            } else if character == "-" || character == "+" {
                flush()
                digits.append(character)
            } else {
                flush()
                if character.isLetter { tokens.append(.command(character)) }
            }
        }
        flush()
        return tokens
    }

    /// An SVG arc from its two ends, as an arc about its center.
    private static func arc( // swiftlint:disable:this function_parameter_count
        _ path: inout Path, from: CGPoint, to: CGPoint, rx: Double, ry: Double, rotation: Double, large: Bool, sweep: Bool
    ) {
        guard rx > 0, ry > 0, from != to else { return path.addLine(to: to) }
        let phi = rotation * Double.pi / 180
        let fromX = Double(from.x), fromY = Double(from.y), toX = Double(to.x), toY = Double(to.y)
        let dx = (fromX - toX) / 2, dy = (fromY - toY) / 2
        let x1: Double = cos(phi) * dx + sin(phi) * dy
        let y1: Double = -sin(phi) * dx + cos(phi) * dy
        var rx = rx, ry = ry
        let lambda: Double = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
        if lambda > 1 {
            rx *= lambda.squareRoot()
            ry *= lambda.squareRoot()
        }
        let numerator: Double = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator: Double = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var factor: Double = max(0, numerator / denominator).squareRoot()
        if large == sweep { factor = -factor }
        let cxp: Double = factor * rx * y1 / ry
        let cyp: Double = -factor * ry * x1 / rx
        let cx: Double = cos(phi) * cxp - sin(phi) * cyp + (fromX + toX) / 2
        let cy: Double = sin(phi) * cxp + cos(phi) * cyp + (fromY + toY) / 2
        let startAngle: Double = atan2((y1 - cyp) / ry, (x1 - cxp) / rx)
        var delta: Double = atan2((-y1 - cyp) / ry, (-x1 - cxp) / rx) - startAngle
        if sweep, delta < 0 { delta += 2 * Double.pi } else if !sweep, delta > 0 { delta -= 2 * Double.pi }
        let transform = CGAffineTransform(translationX: cx, y: cy).rotated(by: phi).scaledBy(x: rx, y: ry)
        path.addArc(
            center: .zero, radius: 1, startAngle: .radians(startAngle), endAngle: .radians(startAngle + delta),
            clockwise: delta < 0, transform: transform)
    }
}
#endif
