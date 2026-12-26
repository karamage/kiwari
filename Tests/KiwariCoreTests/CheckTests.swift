import Testing
@testable import KiwariCore

@Suite struct CheckTests {
    func codes(_ s: String) throws -> Set<String> { Set(Checker.check(Compiled(try doc(s))).map(\.code)) }

    @Test(arguments: [
        ("wall Z level=L1 from=(1,1) to=(2,2)", "G101"),
        ("wall Z level=L1 from=(500,0) to=(1500,0)", "G102"),
        ("wall Z level=L1 from=(1820,0) to=(1820,2500)", "G103"),
        ("door D in=S at=3600", "G104"),
        ("door A in=S at=900\ndoor B in=S at=1200", "G105"),
        ("window A in=S at=900 height=2500", "G106"),
        ("window A in=S at=1820\nwall Z level=L1 from=(1820,0) to=(1820,2730)", "G107"),
        ("room R level=L1 at=(9000,9000)", "G108"),
        ("room A level=L1 at=(500,500)\nroom B level=L1 at=(900,900)", "G109"),
        ("item I level=L1 type=bed at=(0,1000)", "G111"),
        ("item I level=L1 type=bed at=(1000,1200)\nitem J level=L1 type=desk at=(1000,1200)", "G112"),
        ("door D in=S at=1820\nitem I level=L1 type=desk at=(1820,500)", "G113"),
        ("slab F level=L1 boundary=[(0,0) (1000,1000) (1000,0) (0,1000)]", "G114"),
        ("roof R level=L1 type=hip boundary=[(0,0) (9000,0) (9000,9000) (4000,9000) (4000,4000) (0,4000)]", "G115"),
        ("level L2 elevation=3000", "G116"),
        ("stair T level=L1 at=(0,0)", "G117"),
        ("site boundary=[(0,0) (3000,0) (3000,3000) (0,3000)]", "G120"),
        ("room R level=L1 at=(500,500)", "A201"),
        ("room R level=L1 at=(500,500) use=bedroom", "A205"),
    ])
    func finds(_ extra: String, _ code: String) throws {
        #expect(try !codes(box).contains(code))
        #expect(try codes(box + "\n" + extra).contains(code))
    }

    @Test func japaneseDaylightUsesOneSeventh() throws {
        // 9.937 m² needs 1.4196 m² of glass.
        func jp(_ w: Double) throws -> Set<String> {
            try codes(box.replacingOccurrences(of: "\"Box\"", with: "rules=jp") + "\nroom R level=L1 at=(500,500) use=bedroom\nwindow A in=S at=1820 width=\(w) height=1000")
        }
        #expect(try jp(1419).contains("J301"))
        #expect(try !jp(1420).contains("J301"))
    }
    @Test func coverageAndFloorAreaRatio() throws {
        let s = box + "\nroom R level=L1 at=(500,500)\nsite boundary=[(-1000,-1000) (4640,-1000) (4640,3730) (-1000,3730)]"
        let m = Metrics(Compiled(try doc(s)))
        #expect(close(m.coverage, 9.9372 / 26.6772 * 100, 0.01))
        #expect(try codes(s + " coverage=37").contains("J305"))
        #expect(try !codes(s + " coverage=38").contains("J305"))
    }
    @Test func unreachableRoom() throws {
        let s = box + "\nwall P level=L1 from=(1820,0) to=(1820,2730)\nroom A level=L1 at=(500,500)\nroom B level=L1 at=(3000,500)\ndoor D in=S at=900"
        #expect(try codes(s).contains("A202"))
        #expect(try !codes(s + "\ndoor D2 in=P at=1300").contains("A202"))
        #expect(try !codes(s.replacingOccurrences(of: "to=(1820,2730)", with: "to=(1820,2730) type=virtual")).contains("A202"))
    }
    @Test func fixesConverge() throws {
        let d = try doc(box + "\nwall P level=L1 from=(1820,0) to=(1820,2500)\ndoor D in=S at=3600\nitem I level=L1 type=desk at=(3300,1500) rotation=270")
        let r = Fixer.fix(d)
        let left = Set(Checker.check(Compiled(r.document)).map(\.code))
        #expect(left.isDisjoint(with: ["G103", "G104", "G111"]), "\(left)")
    }
    @Test func starterTemplateIsClean() throws { #expect(try codes(Templates.starter).isEmpty) }
}

@Suite struct ExportTests {
    @Test func slidingLeaves() throws {
        let b = Compiled(try doc(box + "\ndoor A in=S at=500 width=750 type=sliding\ndoor B in=S at=2300 width=2500 type=sliding\nwindow C in=N at=1800 width=1650\nwindow D in=N at=1800 width=2000 panels=4")).building
        #expect(b.openings.map(\.leaves) == [1, 4, 2, 4])
        #expect((0..<4).map(b.openings[1].track) == [0, 1, 1, 0] && (0..<2).map(b.openings[2].track) == [0, 1])
    }
    @Test func ifcHasEverythingAndStableIds() throws {
        let c = Compiled(try doc(Templates.starter)), s = IFCExporter.export(c)
        for (entity, n) in [("IFCWALL(", 6), ("IFCDOOR(", 3), ("IFCWINDOW(", 3), ("IFCSPACE(", 3), ("IFCOPENINGELEMENT(", 6), ("IFCROOF(", 1)] {
            #expect(s.components(separatedBy: "=" + entity).count - 1 == n, "\(entity)")
        }
        func ids(_ s: String) -> [Substring] { s.split(separator: "\n").filter { $0.contains("=IFCWALL(") }.map { $0.split(separator: "'")[1] } }
        #expect(ids(s) == ids(IFCExporter.export(c)) && Set(ids(s)).count == 6 && ids(s).allSatisfy { $0.count == 22 })
        #expect(IFCExporter.str("壁's") == "'\\X2\\58C1\\X0\\''s'")
    }
    @Test func csvEscapesAndDefusesFormulas() {
        let s = Schedule(id: "x", title: "", ja: "", columns: ["a"], rows: [["=HYPERLINK(1)"], ["a,\"b\""], ["-5"]])
        #expect(s.csv == "a\n'=HYPERLINK(1)\n\"a,\"\"b\"\"\"\n-5\n")
    }
    @Test func svgEscapesLabels() throws {
        let c = Compiled(try doc(box + "\nroom R \"<script>&\" level=L1 at=(500,500)"))
        let s = SVGExporter.export(PlanDrawing(c, level: "L1")!)
        #expect(!s.contains("<script>") && s.contains("&lt;script&gt;&amp;"))
    }
}
