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
    @Test func deepExpressionsAreRefused() async throws {
        let n = 100_000, chain = (1...3000).map { "param p\($0) = \($0 < 3000 ? "p\($0 + 1)" : "1") + 1" }.joined(separator: "\n")
        for s in [String(repeating: "(", count: n) + "1" + String(repeating: ")", count: n), String(repeating: "-", count: n) + "a", String(repeating: "abs(", count: n), String(repeating: "[", count: n), "1" + String(repeating: "+1", count: n), "1" + String(repeating: "*2", count: n)] {
            #expect(!Document.parse("param a = \(s)").1.isEmpty)
        }
        // On a small stack, like the ones agents' requests run on.
        let left = await Task.detached { Checker.check(Compiled(Document.parse(chain).0)).count }.value
        #expect(left > 0)
        #expect(try doc("param a = 1+2+3*(4+5)-min(6,7)/(8+9*(1+2))").elements.count == 1)
    }
    /// Every number in the language at its extremes: nothing may crash, whatever is drawn or exported.
    @Test(arguments: Schema.kinds.map(\.kind)) func extremeNumbers(_ kind: Kind) throws {
        let base = try doc("param ken = 1820\n" + box + "\nlevel L2 elevation=3000 height=3000\nwall W1 level=L1 from=(0,5000) to=(9100,5000)"), k = Schema.spec(kind)
        guard kind != .param, case let sample = Document.parse(k.example).0, let e = sample.elements.first else { return }
        for a in k.attrs where a.type == .number {
            for v in ["0", "-1", "0.001", "10000000", "-10000000", "99999999999999999999999999"] {
                var one = e; one[a.name] = .number(Double(v)!)
                let c = Compiled(Document.parse(base.source + "\n" + one.source).0)
                _ = Checker.check(c); _ = IFCExporter.export(c); _ = GLBExporter.export(c)
                for l in c.building.levels { if let p = PlanDrawing(c, level: l.id) { _ = SVGExporter.export(p); _ = DXFExporter.export(p) } }
            }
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
