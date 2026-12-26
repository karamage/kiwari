import Testing
@testable import KiwariCore

func doc(_ s: String) throws -> Document { try Document(source: s) }
func close(_ a: Double, _ b: Double, _ tolerance: Double = 0.01) -> Bool { abs(a - b) <= tolerance }

/// 3640 × 2730 room, walls named S E N W.
let box = """
project "Box"
level L1 height=2800
wall S level=L1 from=(0,0) to=(3640,0) type=exterior thickness=150
wall E level=L1 from=(3640,0) to=(3640,2730) type=exterior thickness=150
wall N level=L1 from=(3640,2730) to=(0,2730) type=exterior thickness=150
wall W level=L1 from=(0,2730) to=(0,0) type=exterior thickness=150
"""

@Suite struct LanguageTests {
    @Test func roundTripKeepsCommentsAndExpressions() throws {
        let s = """
        # header

        project "家 \\"A\\"" rules=jp
        param ken = 1820 "一間" min=1600  # bay
        level L1 elevation=0
        # south
        wall W1 "南" level=L1 from=(0,0) to=(ken*2.5-(100-20),-ken) thickness=max(100, ken/12)  # keep
        # end

        """
        let d = try doc(s)
        #expect(d.source == s)
        #expect(try doc(d.source) == d)
    }
    @Test func printerKeepsMeaning() throws {
        for (src, v) in [("10-(4-3)", 9.0), ("(1+2)*3", 9), ("12/(2*3)", 2), ("-(2+3)*2", -10), ("2*-3", -6), ("round(1234,100)", 1200), ("1.5m+20cm", 1700)] {
            let d = try doc("param a = \(src)")
            let again = try doc(d.source)
            #expect(try Evaluator(again).value("a", "value") == .number(v), "\(src) → \(d.source)")
        }
    }
    @Test func reportsEveryErrorWithItsLine() {
        let (d, e) = Document.parse("wal W1 level=L1\nlevel L1\nwall W1 levl=L1\nlevel L1\ndoor D1 type=swinging")
        #expect(d.elements.map(\.id) == ["L1"])
        #expect(e.map(\.line) == [1, 3, 4, 5])
        #expect(e[0].message.contains("did you mean 'wall'"))
        #expect(e[1].message.contains("did you mean 'level'"))
    }
    @Test func hostileInputDoesNotCrash() {
        for s in ["(", "[", "\"", "wall", "wall W1 from=", "param", "param a", "param a =", "wall W1 from=((((", "=", "]]))", "#", "wall W1 from=[(0,0)", "\u{0}", "door D1 at=1e9999", "param a = 1/0", "param a = 99999999999999999999999999"] {
            let (d, _) = Document.parse(s)
            _ = Checker.check(Compiled(d))
        }
    }
    @Test func evaluatesReferencesAndFindsCycles() throws {
        let d = try doc("level L1 height=3000\nwall W1 level=L1 from=(0,0) to=(W2.length,0)\nwall W2 level=L1 from=(0,0) to=(0,4000)")
        let e = Evaluator(d)
        #expect(try e.value("W1", "length") == .number(4000))
        #expect(try e.value("W1", "height") == .number(3000))
        let (_, errors) = Building.evaluate(try doc("param a = b\nparam b = a+1"))
        #expect(errors.count == 2)
        #expect(errors[0].message.contains("circular"))
    }
    @Test func brokenElementDoesNotTakeTheRestDown() throws {
        let (b, e) = Building.evaluate(try doc(box + "\nwall X level=L9 from=(0,0) to=(1,1)"))
        #expect(b.walls.count == 4)
        #expect(e.map(\.elements) == [["X"]])
    }
    @Test func schemaExamplesParse() throws {
        for k in Schema.kinds { _ = try doc((k.kind == .param ? "" : "param ken = 1820\n") + k.example) }
    }
}
