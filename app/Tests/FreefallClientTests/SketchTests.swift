import CoreGraphics
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// Free drawing (board, box, ellipse, line, draw, text): the mirror of tests/test_sketch.py.
@Suite struct SketchTests {
    func parse(_ s: String) -> ParsedLine? { CommandParser.parse(s, width: 1000, height: 500) }
    func line(_ s: String) -> SketchLine? { if case .sketch(let l)? = parse(s)?.command { return l }; return nil }
    func rejected(_ s: String) -> String? { if case .rejected(let r)? = parse(s)?.result { return r }; return nil }

    @Test func grammar() {
        #expect(line(#"box 10 20 100 50 "Web\nserver" Blue fill"#) == SketchLine(.box, [10, 20, 100, 50], text: "Web\nserver", color: .blue, options: ["fill"]))
        #expect(line("rect 10, 20, 100, 50 grey") == SketchLine(.box, [10, 20, 100, 50], color: .gray))
        #expect(line("ink line 1 2 30 40 arrow") == SketchLine(.line, [1, 2, 30, 40], options: ["arrow"]))
        #expect(line("draw 1 1 5 5 9 2 red")?.numbers == [1, 1, 5, 5, 9, 2])
        #expect(line("polygon 10 10 100 10 50 80 red fill") == SketchLine(.polygon, [10, 10, 100, 10, 50, 80], color: .red, options: ["fill"]))
        #expect(line(#"tooltip 10 20 "Oui, je t'entends.""#) == SketchLine(.tooltip, [10, 20], text: "Oui, je t'entends."))
        #expect(line(#"text 5 6 "it's \"5: ok\"" large"#) == SketchLine(.text, [5, 6], text: #"it's "5: ok""#, options: ["large"]))
        #expect(line("board 0 0 900 400 dark")?.options == ["dark"])
        for prose in ["Draw a cat", "text me later", "box it up", "line by line", "polygon soup"] { #expect(parse(prose) == nil, "\(prose)") }
        for (bad, why) in [("draw 1 2 3", "2-64 points"), ("polygon 1 1 3 3", "3-64 points"),
                           ("polygon 1 1 3 3 5 5 pink", "unknown polygon option"), ("box 1 1 5 5 pink", "unknown box option"), ("text 5 5", "needs X Y"),
                           ("line 1 1 1 1", "two different"), ("box 1 1 0 5", "positive W H"), ("line 1 1 5000 5", "outside"),
                           (#"line 1 1 5 5 "x""#, "takes no text"), ("board 1 1 5 5 red", "unknown board option")] {
            #expect(rejected(bad)?.contains(why) == true, "\(bad): \(rejected(bad) ?? "accepted")")
        }
        #expect(rejected("draw" + String(repeating: " 1 2", count: 65)) != nil)
    }

    @Test func drawingNeverActs() throws {
        let m = Mapping(shotW: 1000, shotH: 500, display: DisplayGeometry(id: 1, x: 100, y: 50, widthPt: 500, heightPt: 250, scale: 2))
        for s in ["board 0 0 9 9", "box 0 0 9 9", "ellipse 0 0 9 9", "line 0 0 9 9", "draw 0 0 9 9",
                  "polygon 0 0 9 0 4 9", #"text 0 0 "x""#, #"tooltip 0 0 "ok""#] {
            let c = try #require(parse(s)?.command)
            var held = HeldState()
            #expect(c.isShow && c.isGuideSafe && !c.isMutating && c.point == nil)
            #expect(try EventPlanner.plan(c, mapping: m, held: &held).isEmpty)
        }
        let box = ClientSession.shape(try #require(line("box 100 100 200 100")), mapping: m)
        #expect(abs(box.rect.width - 100) < 0.2 && abs(box.rect.height - 50) < 0.2 && abs(box.rect.minX - 150.3) < 0.2)
        #expect(box.clip == CGRect(x: 100, y: 50, width: 500, height: 250))
    }

    @Test func drawingStaysUntilCleared() {
        let b = BuddyModel()
        let t = BuddyModel.now
        for _ in 0..<3 { b.add(.init(.box), now: t) }
        b.advance(pointer: .zero, now: t + 600)
        #expect(b.sketch.count == 3 && b.sketch[0].start == t)
        #expect(Theme.Motion.reduce || b.sketch[1].start > t)  // one after the other
        // Finished: later frames compare equal, so nothing is redrawn.
        #expect(SketchLayer(shapes: b.sketch, origin: .zero, time: t + 10) == SketchLayer(shapes: b.sketch, origin: .zero, time: t + 20))
        for _ in 0..<200 { b.add(.init(.box), now: t) }
        #expect(b.sketch.count == BuddyModel.maxSketch)
        b.clearInk()
        #expect(b.sketch.isEmpty)
    }
}
