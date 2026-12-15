import Foundation

/// One free drawing line (mirror of `_sketch_line` in `freefall/commands.py`):
///
///     board X Y W H [dark]        box|ellipse X Y W H ["label"] [COLOR] [fill] [small|large]
///     line X1 Y1 X2 Y2 [COLOR] [arrow]
///     draw X1 Y1 X2 Y2 ... [COLOR] [fill]      polygon X1 Y1 X2 Y2 X3 Y3 ... [COLOR] [fill]
///     text X Y "words" [COLOR] [small|large]      tooltip X Y "short answer" [COLOR] [small|large]
///
/// Drawn on the overlay only, and kept there until `clear`.
public struct SketchLine: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case board, box, ellipse, line, draw, polygon, text, tooltip }
    public enum Ink: String, CaseIterable, Sendable { case red, orange, yellow, green, blue, purple, gray, black, white }

    public var kind: Kind
    /// x and y alternating: corner and size for board, box and ellipse.
    public var numbers: [Int]
    public var text = ""
    /// nil: a colour that reads well on what is behind.
    public var color: Ink?
    public var options: Set<String> = []

    public init(_ kind: Kind, _ numbers: [Int], text: String = "", color: Ink? = nil, options: Set<String> = []) {
        self.kind = kind
        self.numbers = numbers
        self.text = text
        self.color = color
        self.options = options
    }

    public static let maxPoints = 64
    public static let maxText = 300
    static let verbs = Set(Kind.allCases.map(\.rawValue))
    static let allowed: [Kind: Set<String>] = [
        .line: ["arrow"], .box: ["fill", "small", "large"], .ellipse: ["fill", "small", "large"],
        .draw: ["fill"], .polygon: ["fill"], .text: ["small", "large"], .tooltip: ["small", "large"], .board: ["dark", "light"],
    ]
    static let usage: [Kind: String] = [
        .line: "line needs X1 Y1 X2 Y2", .box: "box needs X Y W H", .ellipse: "ellipse needs X Y W H",
        .draw: "draw needs X1 Y1 X2 Y2 ... (2-64 points)", .polygon: "polygon needs X1 Y1 X2 Y2 X3 Y3 ... (3-64 points)",
        .text: "text needs X Y \"words\"", .tooltip: "tooltip needs X Y \"words\"", .board: "board needs X Y W H",
    ]

    enum Parsed { case line(SketchLine), rejected(String), prose }

    static func parse(_ kind: Kind, _ tail: String, inBounds: (Int, Int) -> Bool) -> Parsed {
        guard tail.range(of: #"^-?\d"#, options: .regularExpression) != nil else { return .prose }
        var rest = tail, text = "", quoted = false
        if let q = rest.range(of: #""(?:\\.|[^"\\])*""#, options: .regularExpression) {
            quoted = true
            text = CommandParser.unquote(String(rest[q])).replacingOccurrences(of: "\t", with: " ")
            rest.replaceSubrange(q, with: " ")
        }
        let tokens = rest.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ":" }).map(String.init)
        let count = tokens.firstIndex { !CommandParser.isNumber($0) } ?? tokens.count
        let usage = Self.usage[kind]!
        let counts: Bool
        switch kind {
        case .draw: counts = count >= 4 && count % 2 == 0 && count <= 2 * maxPoints
        case .polygon: counts = count >= 6 && count % 2 == 0 && count <= 2 * maxPoints
        default: counts = count == (kind == .text || kind == .tooltip ? 2 : 4)
        }
        guard counts, let v = CommandParser.nums(tokens, count) else { return .rejected(usage) }
        var out = SketchLine(kind, v, text: text)
        for t in tokens[count...] {
            let w = t.lowercased() == "grey" ? "gray" : t.lowercased()
            if kind != .board, let c = Ink(rawValue: w) {
                out.color = c
            } else if allowed[kind]!.contains(w) {
                out.options.insert(w)
            } else {
                return .rejected("unknown \(kind.rawValue) option '\(t)'")
            }
        }
        if kind == .text || kind == .tooltip, text.allSatisfy(\.isWhitespace) { return .rejected(usage) }
        if quoted, ![.text, .tooltip, .box, .ellipse].contains(kind) { return .rejected("\(kind.rawValue) takes no text; use a text line") }
        // Scalars, like Python's len().
        if text.unicodeScalars.count > maxText
            || text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" }) {
            return .rejected("drawn text must be 1-\(maxText) printable chars")
        }
        let points = [.line, .draw, .polygon].contains(kind) ? v : Array(v.prefix(2))
        for i in stride(from: 0, to: points.count, by: 2) where !inBounds(points[i], points[i + 1]) {
            return .rejected("\(kind.rawValue) point outside screenshot")
        }
        if [.box, .ellipse, .board].contains(kind), v[2] <= 0 || v[3] <= 0 { return .rejected("\(kind.rawValue) needs positive W H") }
        if kind == .line, v[0] == v[2], v[1] == v[3] { return .rejected("line needs two different points") }
        return .line(out)
    }
}
