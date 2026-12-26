import Testing
@testable import KiwariCore

func edit(_ s: String, _ d: Document) throws -> Document { try Workspace.evaluate(s, on: d).document }

@Suite struct EditTests {
    @Test func upsertChangesOnlyWhatIsGiven() throws {
        let d = try edit("wall S thickness=200\nwall level=L1 from=(0,0) to=(1000,1000)", try doc(box))
        #expect(d["S"]?.source == "wall S level=L1 from=(0,0) to=(3640,0) type=exterior thickness=200")
        #expect(d["W1"] != nil)
    }
    @Test func allOrNothing() throws {
        let d = try doc(box)
        #expect(throws: Workspace.Rejected.self) { try edit("set S thickness=200\nset NOPE thickness=1", d) }
        #expect(throws: Workspace.Rejected.self) { try edit("door D in=NOPE at=1", d) }
        #expect(throws: Workspace.Rejected.self) { try edit("set S to=(D.length,0)", d) }
    }
    @Test func movingAWallKeepsRoomsClosed() throws {
        let d = try edit("window A in=N at=3000 width=600\nroom R level=L1 at=(500,500)\nmove E by=(910,0)", try doc(box))
        let c = Compiled(d)
        #expect(close(c.rooms[0].area, 4.55 * 2.73, 1e-6))
        // N starts at the moved wall, so its window must stay in place on plan.
        let o = c.building.openings[0]
        #expect(close(c.building.wall("N")!.point(at: o.at).x, 640))
    }
    @Test func movesKeepExpressions() throws {
        let d = try edit("move A by=(100,-50)", try doc("param k = 1000\nlevel L1\ncolumn A level=L1 at=(k*2,0)"))
        #expect(d["A"]?["at"]?.source == "(k*2+100,-50)")
        #expect(try edit("move A by=(-100,50)", d)["A"]?["at"]?.source == "(k*2,0)")
    }
    @Test func copyStoreyRemapsHosts() throws {
        let d = try edit("level L2 elevation=2800\ndoor D1 in=S at=900\ncopy all on=L1 to=L2", try doc(box))
        #expect(d.all(.wall).count == 8 && d.all(.door).count == 2)
        let host = d["D2"]?["in"]?.source
        #expect(host != "S" && d[host!]?["level"] == .word("L2"))
    }
    @Test func deleteCascades() throws {
        let r = try Workspace.evaluate("delete S", on: edit("door D1 in=S at=900\nnote N1 about=D1 text=\"x\"", doc(box)))
        #expect(r.document["D1"] == nil && r.document["N1"] == nil)
        #expect(r.remarks.count == 1)
    }
    @Test func renameUpdatesReferencesButNotWords() throws {
        let d = try edit("rename W to=glass\nset S to=(glass.length,0)\nrename glass to=west", try doc(box))
        #expect(d["S"]?["to"]?.source == "(west.length,0)")
        let e = try edit("wall G level=L1 from=(0,9000) to=(9,9000) type=glass\nrename W to=glass\nrename glass to=west", try doc(box))
        #expect(e["G"]?["type"] == .word("glass"))
    }
    @Test func mirrorTwiceIsIdentity() throws {
        let d = try doc(box + "\nitem I level=L1 type=sofa at=(1000,700) rotation=30\nstair T level=L1 at=(0,0) direction=20 shape=L\ndoor D in=S at=900")
        for axis in ["x", "y"] {
            let r = Building.evaluate(try edit("mirror all on=L1 axis=\(axis) at=1000\nmirror all on=L1 axis=\(axis) at=1000", d)).0
            #expect(close(r.items[0].rotation, 30) && close(r.stairs[0].direction, 20) && r.stairs[0].turnsLeft && r.openings[0].opensLeft)
        }
    }
    @Test func splitKeepsOpeningsInPlace() throws {
        let d = try edit("door A in=S at=600 width=700\ndoor B in=S at=3000 width=700\nsplit S at=1800", try doc(box))
        let b = Building.evaluate(d).0
        #expect(b.openings.map { b.wall($0.wall)!.point(at: $0.at).x } == [600, 3000])
        #expect(throws: Workspace.Rejected.self) { try edit("split S at=600", d) }
    }
    @Test func wallChain() throws {
        let r = try Workspace.evaluate("level L1\nwalls EXT level=L1 points=[(0,0) (9000,0) (9000,5000) (0,5000)] type=exterior thickness=150", on: Document())
        #expect(r.created == ["EXT1", "EXT2", "EXT3", "EXT4"])
        #expect(Compiled(r.document).plans[0].faces.count == 1)
    }
}

@Suite struct ReviewTests {
    let agent = Author("Claude", isAgent: true), me = Author("Aki")

    @Test func agentEditsStayInAProposal() throws {
        var w = Workspace(try doc(box))
        let o = try w.edit("set S thickness=200", by: agent, message: "thicker")
        #expect(o.proposal == "P1" && w.document["S"]?["thickness"] == .number(150))
        try w.edit("set E thickness=200", by: agent, message: "more")
        #expect(w.proposals.count == 1 && w.proposals[0].changes.count == 2)
        try w.accept("P1", by: me)
        #expect(w.document["S"]?["thickness"] == .number(200) && w.proposals[0].status == .accepted)
        #expect(w.revision.author == agent)
        w.undo()
        #expect(w.document["S"]?["thickness"] == .number(150))
    }
    @Test func proposalFollowsMain() throws {
        var w = Workspace(try doc(box))
        try w.edit("set S thickness=200", by: agent, message: "a")
        try w.edit("set S height=2400\nset E thickness=180", by: me, message: "b")
        w.syncAll()
        #expect(w.proposals[0].changes.map(\.id) == ["S"])
        #expect(w.proposals[0].document["S"]?["height"] == .number(2400))
        #expect(w.proposals[0].conflicts.isEmpty)
    }
    @Test func partialAcceptKeepsTheRestOpen() throws {
        var w = Workspace(try doc(box))
        try w.edit("set S thickness=200\nset E thickness=200", by: agent, message: "a")
        try w.accept("P1", only: ["S"], by: me)
        #expect(w.document["S"]?["thickness"] == .number(200) && w.document["E"]?["thickness"] == .number(150))
        #expect(w.proposals[0].status.isActive && w.proposals[0].changes.map(\.id) == ["E"])
        // Something that hangs on an element left out must not slip in half.
        try w.edit("wall Z level=L1 from=(0,0) to=(500,500)\ndoor D in=Z at=250 width=300", by: agent, message: "b")
        #expect(throws: Workspace.Rejected.self) { try w.accept("P1", only: ["D"], by: me) }
    }
    @Test func mergeReportsRealConflicts() throws {
        let base = try doc(box)
        let m = Merge(base: base, ours: try edit("set S thickness=100\ndelete N", base), theirs: try edit("set S thickness=200\nset N thickness=99", base))
        #expect(Set(m.conflicts.map(\.id)) == ["S", "N"])
        #expect(m.document["S"]?["thickness"] == .number(200))
        let keep = Merge(base: base, ours: try edit("set S thickness=100", base), theirs: try edit("delete S", base))
        #expect(keep.document["S"] != nil && keep.conflicts.count == 1, "an edited element is never deleted silently")
    }
    @Test func directModeCommits() throws {
        var w = Workspace(try doc(box)); w.reviewsAgents = false
        #expect(try w.edit("set S thickness=200", by: agent, message: "x").proposal == nil)
        #expect(w.history.count == 2)
    }
}
