import KiwariCore

/// Text handed to agents. Kept short: every token here is paid for on every session.
public enum Guide {
    public static let instructions = """
    Kiwari is a BIM editor you share with a person. The building is source code: one element per line, millimetres, +Y up on plan.
    Loop: read → edit (small script) → look at the problems it returns → render to see it → repeat until clean → review submit.
    Read `guide` once before your first edit. Put shared dimensions in `param`s and use expressions (`from=(ken*2,0)`), so the person can tune the design with a slider.
    When the person watches (`context` tells you), your edits form a proposal they accept or reject; use `context` to learn what "this" means and `show` to point at things.
    """

    public static func text(_ topic: String) -> String {
        switch topic {
        case "elements": return Schema.reference()
        case "edit": return EditScript.reference
        case "checks": return checks
        default: return """
        # Kiwari language
        One statement per line: `kind ID "label" attr=value …`. `#` starts a comment. Units: mm (write `3.64m` if you like). Angles in degrees, counter-clockwise from +X. Points `(x,y)`, lists `[(0,0) (1000,0)]`.
        Expressions: `+ - * /`, `min max abs sqrt floor ceil round sin cos tan`, params, and properties of other elements: `W1.length/2`, `W1.from.x`, `L1.top`.

        \(Schema.kinds.map { "- `\($0.example)`" }.joined(separator: "\n"))

        # Editing
        \(EditScript.reference)

        # How to lay out a building
        1. `param`s, `project rules=…`, `site`, `level`s (second level: `elevation=L1.elevation+L1.height`).
        2. Outer walls as a loop: `walls EXT level=L1 points=[…] type=exterior thickness=150`. Then partitions whose ends lie exactly on other walls' centrelines.
        3. `room`s: one point inside each enclosed space. Areas and adjacency come out by themselves. Open plan: separate with `type=virtual` walls.
        4. Doors and windows by distance from the wall's `from` point. `side=left` opens to the left when walking from→to.
        5. `slab` per level, `stair` (≈2700 long as U-shape 1820 wide), `roof` on the top level; gable end walls get `top=roof`.
        6. Items last. At rotation 0 the back is at +Y: against the north wall use 0, west wall 90, south wall 180, east wall 270. Centre = wall face ± depth/2.
        Typical clear sizes: corridor 780+, door 750–900, stair riser ≤200 tread ≥225, ceiling 2400, toilet room 910×1820 between centrelines, unit bath 1820×1820, double bedroom 10 m²+.

        Topics for more: elements (every attribute), edit, checks.
        """
        }
    }

    static let checks = """
    error = wrong or not allowed, warning = probably wrong, info = worth knowing. Many findings carry a `fix:` script you can pass to `edit`; `check fix=true` applies them all.
    E001 syntax · E002 evaluation (unknown ids, cycles, types)
    G101 degenerate wall · G102 overlapping walls · G103 wall end just misses another wall · G104 opening outside its wall · G105 openings overlap · G106 opening higher than wall · G107 wall runs into an opening
    G108 room not enclosed · G109 several rooms in one space · G110 enclosed space without room · G111 item in wall · G112 items overlap · G113 item blocks a door · G114 bad outline · G115 roof shape · G116 storey heights disagree · G117 stair does not arrive · G118 stair hits wall · G119 ceiling too high · G120 outside the site
    A201 no entrance · A202 unreachable room · A203 narrow corridor · A204 narrow door · A205 habitable room without window · A206 stair comfort
    rules=jp adds: J301 daylight 1/7 · J302 ventilation 1/20 · J303 ceiling 2100 · J304 stair dimensions · J305 coverage · J306 floor area ratio · J307 distance to boundary · J309 railing height
    The J checks are simplified pre-checks, not a compliance review: say so when you report on them.
    """
}
