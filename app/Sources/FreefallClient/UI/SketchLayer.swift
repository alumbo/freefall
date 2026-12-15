import SwiftUI

extension BuddyModel {
    /// One free drawing shape on the overlay, in global points. Stays until cleared.
    public struct Sketch: Equatable {
        public enum Kind: Equatable { case board(dark: Bool), box, ellipse, line(arrow: Bool), draw, polygon, text, tooltip }
        public var kind: Kind
        /// The stroke for line and draw; empty otherwise.
        public var points: [CGPoint] = []
        /// Board, box and ellipse; for text its top-left corner.
        public var rect: CGRect = .zero
        public var text = ""
        /// nil: picked to read well on what is behind.
        public var color: Color?
        /// Text on a fill of this colour is dark instead of white.
        public var lightFill = false
        public var fill = false
        public var fontSize: CGFloat = 17
        /// Where drawing is allowed (the captured screen), global points.
        public var clip: CGRect = .infinite
        public var start: Double = 0
        public var duration: Double = 0.3

        public init(_ kind: Kind) { self.kind = kind }

        func progress(at t: Double) -> Double { duration <= 0 ? 1 : max(0, min(1, (t - start) / duration)) }
    }
}

/// The free drawing on one screen. `time` stops at the end of the last stroke,
/// so a finished drawing compares equal and is not redrawn 60 times a second.
struct SketchLayer: View, Equatable {
    let shapes: [BuddyModel.Sketch]
    let origin: CGPoint
    let time: Double

    init(shapes: [BuddyModel.Sketch], origin: CGPoint, time: Double) {
        self.shapes = shapes
        self.origin = origin
        self.time = min(time, shapes.map { $0.start + $0.duration }.max() ?? 0)
    }

    var body: some View {
        Canvas { ctx, size in
            for (i, s) in shapes.enumerated() {
                let p = s.progress(at: time)
                guard p > 0 else { continue }
                var c = ctx
                if !s.clip.isInfinite { c.clip(to: Path(s.clip.offsetBy(dx: -origin.x, dy: -origin.y))) }
                let anchor = s.points.first ?? CGPoint(x: s.rect.midX, y: s.rect.midY)
                let spot = s.kind == .text ? s.rect.origin : anchor
                let board = shapes[..<i].last { if case .board = $0.kind { return $0.rect.contains(spot) }; return false }
                draw(s, p, on: board.map { $0.kind == .board(dark: true) }, &c, size)
            }
        }
        .allowsHitTesting(false)
    }

    /// `onDark`: the board behind is dark; nil when there is no board.
    func draw(_ s: BuddyModel.Sketch, _ p: Double, on onDark: Bool?, _ c: inout GraphicsContext, _ size: CGSize) {
        let r = s.rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let plain: Color = onDark.map { $0 ? Color(white: 0.95) : Color(white: 0.12) } ?? Theme.Palette.canopy
        let color = s.color ?? plain
        // Over an app nothing guarantees contrast: a soft halo keeps strokes readable.
        if onDark == nil { c.addFilter(.shadow(color: .black.opacity(0.35), radius: 2)) }
        switch s.kind {
        case .board(let dark):
            c.opacity = p
            let path = Path(roundedRect: r, cornerRadius: 14)
            c.fill(path, with: .color((dark ? Color(white: 0.11) : Color(red: 0.99, green: 0.985, blue: 0.97)).opacity(0.58)))
            c.stroke(path, with: .color(dark ? .white.opacity(0.14) : .black.opacity(0.10)), lineWidth: 1)
        case .box, .ellipse:
            let path = s.kind == .box ? Path(roundedRect: r, cornerRadius: min(10, min(r.width, r.height) / 4)) : Path(ellipseIn: r)
            if s.fill { c.fill(path, with: .color(color.opacity(p))) }
            c.stroke(path.trimmedPath(from: 0, to: p), with: .color(color), style: Self.pen)
            guard !s.text.isEmpty else { return }
            // Default fill on a dark board is near-white, so its text is dark.
            let light = s.lightFill || (s.color == nil && onDark == true)
            label(s.text, in: s.kind == .box ? r.insetBy(dx: 8, dy: 5) : r.insetBy(dx: r.width * 0.15, dy: r.height * 0.15),
                  size: s.fontSize, color: (s.fill ? (light ? Color(white: 0.1) : .white) : color).opacity(p), &c)
        case .line(let arrow):
            let a = local(s.points[0]), b = local(s.points[1])
            let tip = CGPoint(x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p)
            if arrow {
                InkLayer.arrow(&c, from: a, to: tip, color: color)
            } else {
                c.stroke(Path { $0.move(to: a); $0.addLine(to: tip) }, with: .color(color), style: Self.pen)
            }
        case .draw:
            let path = Self.smooth(s.points.map(local), closed: s.fill)
            if s.fill { c.fill(path, with: .color(color.opacity(0.85 * p))) }
            c.stroke(path.trimmedPath(from: 0, to: p), with: .color(color), style: Self.pen)
        case .polygon:
            let pts = s.points.map(local)
            guard pts.count > 1 else { return }
            let path = Path { path in
                path.move(to: pts[0])
                for pt in pts.dropFirst() { path.addLine(to: pt) }
                path.closeSubpath()
            }
            if s.fill { c.fill(path, with: .color(color.opacity(0.85 * p))) }
            c.stroke(path.trimmedPath(from: 0, to: p), with: .color(color), style: Self.pen)
        case .text:
            let shown = String(s.text.prefix(Int((Double(s.text.count) * p).rounded(.up))))
            let t = c.resolve(Text(shown).font(Self.font(s.fontSize)).foregroundColor(color))
            let room = CGSize(width: max(60, size.width - r.minX - 8), height: max(20, size.height - r.minY))
            c.draw(t, in: CGRect(origin: r.origin, size: t.measure(in: room)))
        case .tooltip:
            let shown = String(s.text.prefix(Int((Double(s.text.count) * p).rounded(.up))))
            let t = c.resolve(Text(shown).font(Self.font(s.fontSize)).foregroundColor(s.color ?? .white))
            let m = t.measure(in: CGSize(width: 320, height: 1000))
            let padX: CGFloat = 12, padY: CGFloat = 8
            let w = min(320, ceil(m.width)) + padX * 2, h = ceil(m.height) + padY * 2
            let x = min(max(8, r.minX), max(8, size.width - w - 8))
            let y = min(max(8, r.minY), max(8, size.height - h - 8))
            let box = CGRect(x: x, y: y, width: w, height: h)
            c.opacity = p
            let path = Path(roundedRect: box, cornerRadius: min(12, h / 2))
            c.fill(path, with: .color(Color(white: 0.08).opacity(0.88)))
            c.stroke(path, with: .color(.white.opacity(0.18)), lineWidth: 1)
            c.draw(t, in: box.insetBy(dx: padX, dy: padY))
        }
    }

    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }

    static let pen = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
    static func font(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }

    /// Every line centred, and the whole shrunk until it fits (never below 9 pt).
    func label(_ text: String, in box: CGRect, size: CGFloat, color: Color, _ c: inout GraphicsContext) {
        guard box.width > 4, box.height > 4 else { return }
        let big = CGSize(width: 10_000, height: 10_000)
        var pt = size
        while true {
            func line(_ t: String) -> GraphicsContext.ResolvedText { c.resolve(Text(t).font(Self.font(pt)).foregroundColor(color)) }
            var lines: [String] = []
            for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
                var current = ""
                for word in paragraph.split(separator: " ") {
                    let longer = current.isEmpty ? String(word) : current + " " + word
                    if !current.isEmpty, line(longer).measure(in: big).width > box.width {
                        lines.append(current)
                        current = String(word)
                    } else {
                        current = longer
                    }
                }
                lines.append(current)
            }
            let resolved = lines.map(line)
            let widths = resolved.map { $0.measure(in: big).width }
            let h = line("Ag").measure(in: big).height
            if pt > 9, h * CGFloat(lines.count) > box.height || (widths.max() ?? 0) > box.width {
                pt -= 1
                continue
            }
            var y = box.midY - h * CGFloat(lines.count) / 2 + h / 2
            for l in resolved {
                c.draw(l, at: CGPoint(x: box.midX, y: y))
                y += h
            }
            return
        }
    }

    /// One flowing stroke: curves between the midpoints of the given points.
    static func smooth(_ pts: [CGPoint], closed: Bool) -> Path {
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        return Path { path in
            guard pts.count > 1 else { return }
            path.move(to: pts[0])
            for i in 1..<max(1, pts.count - 1) { path.addQuadCurve(to: mid(pts[i], pts[i + 1]), control: pts[i]) }
            path.addLine(to: pts[pts.count - 1])
            if closed { path.closeSubpath() }
        }
    }
}
