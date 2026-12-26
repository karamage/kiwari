# Kiwari language
One statement per line: `kind ID "label" attr=value …`. `#` starts a comment. Units: mm (write `3.64m` if you like). Angles in degrees, counter-clockwise from +X. Points `(x,y)`, lists `[(0,0) (1000,0)]`.
Expressions: `+ - * /`, `min max abs sqrt floor ceil round sin cos tan`, params, and properties of other elements: `W1.length/2`, `W1.from.x`, `L1.top`.

- `project "Engawa House" rules=jp`
- `param ken = 1820 min=1600 max=2000 "one bay"`
- `site boundary=[(0,0) (15000,0) (15000,12000) (0,12000)] coverage=60 far=200`
- `level L1 "1F" elevation=450 height=2800 ceiling=2400`
- `grid X1 from=(0,-1000) to=(0,9000)`
- `wall W1 level=L1 from=(0,0) to=(ken*5,0) type=exterior thickness=150`
- `door D1 in=W1 at=1200 width=800 height=2000 type=swing side=left hinge=start`
- `window WN1 in=W1 at=2700 width=1650 height=1100 sill=900`
- `column C1 level=L1 at=(0,0) width=120 depth=120`
- `beam B1 level=L1 from=(0,0) to=(3640,0) width=120 depth=240`
- `slab S1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)]`
- `roof RF1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)] type=gable pitch=4 overhang=600`
- `stair ST1 level=L1 at=(5000,1000) direction=90 width=900 shape=U turn=left`
- `rail RL1 level=L2 path=[(0,0) (3000,0)] height=1100`
- `block BK1 level=L1 boundary=[(0,0) (900,0) (900,450) (0,450)] height=420 material=stone`
- `room LDK "Living" level=L1 at=(3000,2500) use=ldk`
- `item I1 level=L1 type=sofa at=(2000,1200) rotation=180`
- `note N1 about=W1 author="Aki" text="Can this wall go?"`

# Editing
One statement per line. All or nothing: any error leaves the model untouched.
- `<kind> ID "label" attr=value …` creates an element, or updates only the given attributes if ID exists. Omit ID to get one generated.
- `set ID… attr=value …` / `unset ID… attr…` change or reset attributes of existing elements.
- `delete ID…` also deletes what depends on it (doors in a wall, elements of a level).
- `move ID… by=(dx,dy) [stretch=false]` moves; walls joined at the ends stretch along so rooms stay closed. Openings slide along their wall.
- `copy ID… [by=(dx,dy)] [to=LEVEL]` duplicates, openings included. New ids are reported.
- `rotate ID… by=DEGREES [about=(x,y)]`, `mirror ID… axis=x|y at=COORD` (axis=x flips left-right about x=COORD).
- `walls PREFIX level=L1 points=[(0,0) (9100,0) …] [closed=false] [any wall attribute]` draws a chain of joined walls PREFIX1, PREFIX2 …
- `split W1 at=1800` cuts a wall in two, keeping its openings.
- `rename OLD to=NEW` updates every reference.
- move/copy/delete/rotate/mirror accept `all on=LEVEL [kind=KIND]` instead of ids.

# How to lay out a building
1. `param`s, `project rules=…`, `site`, `level`s (second level: `elevation=L1.elevation+L1.height`).
2. Outer walls as a loop: `walls EXT level=L1 points=[…] type=exterior thickness=150`. Then partitions whose ends lie exactly on other walls' centrelines.
3. `room`s: one point inside each enclosed space. Areas and adjacency come out by themselves. Open plan: separate with `type=virtual` walls.
4. Doors and windows by distance from the wall's `from` point. `side=left` opens to the left when walking from→to.
5. `slab` per level, `stair` (≈2700 long as U-shape 1820 wide), `roof` on the top level; gable end walls get `top=roof`.
6. Items last. At rotation 0 the back is at +Y: against the north wall use 0, west wall 90, south wall 180, east wall 270. Centre = wall face ± depth/2.
Typical clear sizes: corridor 780+, door 750–900, stair riser ≤200 tread ≥225, ceiling 2400, toilet room 910×1820 between centrelines, unit bath 1820×1820, double bedroom 10 m²+.

Topics for more: elements (every attribute), edit, checks.

# Elements
### project
Project header. One per file, no id.
`project "Engawa House" rules=jp`
- `rules` general|jp = general — Rule pack: general good practice, or that plus Japanese Building Standards Act checks.
- `author` "text" — Author.
- `address` "text" — Address.

### param
Named number usable in any expression. Change it and the building follows.
`param ken = 1820 min=1600 max=2000 "one bay"`
- `value` number **required** — Value or expression.
- `min` number — Slider minimum.
- `max` number — Slider maximum.
- `step` number — Slider step.

### site
Lot boundary and zoning. One per file, no id.
`site boundary=[(0,0) (15000,0) (15000,12000) (0,12000)] coverage=60 far=200`
- `boundary` [(x,y) …] — Lot boundary.
- `north` number = 90 — Direction of true north in degrees, counter-clockwise from +X. 90 = north is up.
- `coverage` number — Maximum building coverage ratio, percent.
- `far` number — Maximum floor area ratio, percent.
- `latitude` number = 35.68 — Latitude, for the sun.
- `longitude` number = 139.76 — Longitude, for the sun.

### level
A storey. `elevation` is its finished floor.
`level L1 "1F" elevation=450 height=2800 ceiling=2400`
- `elevation` number = 0 — Finished floor height above ground.
- `height` number = 2800 — Floor-to-floor height. Default height of walls and columns.
- `ceiling` number = 2400 — Default ceiling height of rooms.

### grid
Structural grid line.
`grid X1 from=(0,-1000) to=(0,9000)`
- `from` (x,y) **required** — Start (bubble end).
- `to` (x,y) **required** — End.

### wall
Straight wall. `from`/`to` lie on the centreline; share endpoints exactly so corners join.
`wall W1 level=L1 from=(0,0) to=(ken*5,0) type=exterior thickness=150`
- `level` level id **required** — Level the element belongs to.
- `from` (x,y) **required** — Centreline start.
- `to` (x,y) **required** — Centreline end.
- `type` exterior|interior|glass|low|virtual = interior — virtual = invisible room separator; low = parapet or half wall.
- `thickness` number = 120 — Total thickness.
- `height` number = level.height — Height from `base`.
- `base` number = 0 — Offset of the bottom from the level.
- `top` level|roof = level — roof = extend up to the underside of the roof above (gable ends).
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = plaster — Surface material.

### door
Door hosted in a wall. `at` is the distance from the wall's `from` to the door centre.
`door D1 in=W1 at=1200 width=800 height=2000 type=swing side=left hinge=start`
- `in` wall id **required** — Host wall.
- `at` number **required** — Distance from wall start to the opening centre.
- `width` number = 800 — Width.
- `height` number = 2000 — Height.
- `type` swing|double|sliding|folding|opening = swing — opening = no leaf.
- `panels` number = 0 — Sliding leaves: 1 runs along the wall, 2 or 4 pass each other. 0 = by width.
- `side` left|right = left — Side the leaf swings to, looking from wall start to end.
- `hinge` start|end = start — Jamb that carries the hinge, or that a single sliding leaf opens towards.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Surface material.

### window
Window hosted in a wall.
`window WN1 in=W1 at=2700 width=1650 height=1100 sill=900`
- `in` wall id **required** — Host wall.
- `at` number **required** — Distance from wall start to the opening centre.
- `width` number = 1650 — Width.
- `height` number = 1100 — Height.
- `sill` number = 900 — Sill height above the wall base.
- `type` sliding|fixed|casement = sliding — Operation. Fixed windows do not ventilate.
- `panels` number = 0 — Number of sashes. 0 = by width.

### column
Column.
`column C1 level=L1 at=(0,0) width=120 depth=120`
- `level` level id **required** — Level the element belongs to.
- `at` (x,y) **required** — Centre.
- `shape` rect|round = rect — Section.
- `width` number = 120 — Width (or diameter).
- `depth` number = 120 — Depth.
- `height` number = level.height — Height.
- `base` number = 0 — Offset of the bottom from the level.
- `rotation` number = 0 — Degrees CCW.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Surface material.

### beam
Horizontal beam. `top` is measured from its level.
`beam B1 level=L1 from=(0,0) to=(3640,0) width=120 depth=240`
- `level` level id **required** — Level the element belongs to.
- `from` (x,y) **required** — Start.
- `to` (x,y) **required** — End.
- `width` number = 120 — Width.
- `depth` number = 240 — Depth.
- `top` number = level.height — Top above the level.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Surface material.

### slab
Floor, deck or foundation. Stairs from the level below cut it automatically.
`slab S1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)]`
- `level` level id **required** — Level the element belongs to.
- `boundary` [(x,y) …] **required** — Outline.
- `holes` [[(x,y) …] …] — Openings.
- `thickness` number = 200 — Thickness, downwards.
- `offset` number = 0 — Top surface relative to the level.
- `type` floor|deck|foundation|ground = floor — Only `floor` counts as floor area; ground = paving or planting.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Surface material.

### roof
Roof over a boundary (outer wall centrelines). Sits on the walls of its level.
`roof RF1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)] type=gable pitch=4 overhang=600`
- `level` level id **required** — Level the element belongs to.
- `boundary` [(x,y) …] **required** — Outline without overhang.
- `type` flat|shed|gable|hip = gable — Shape. hip needs a convex boundary.
- `pitch` number = 4 — Rise per 10 of run (4 = 4/10, 4寸勾配).
- `direction` number = 0 — Degrees CCW from +X. gable: ridge direction. shed: uphill direction.
- `overhang` number = 600 — Eaves overhang.
- `thickness` number = 180 — Thickness.
- `base` number = level.height — Height of the eaves line above the level.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = darkmetal — Surface material.

### stair
Stair up to the next level. `at` is the middle of the first riser; it climbs towards `direction`.
`stair ST1 level=L1 at=(5000,1000) direction=90 width=900 shape=U turn=left`
- `level` level id **required** — Level the element belongs to.
- `at` (x,y) **required** — Middle of the first riser.
- `direction` number = 0 — Climbing direction, degrees CCW from +X.
- `shape` straight|L|U = straight — L and U turn on a square landing half way.
- `turn` left|right = left — Turn direction for L and U.
- `width` number = 900 — Clear width.
- `tread` number = 240 — Tread depth.
- `risers` number = 0 — Number of risers. 0 = computed for risers of 200 or less.
- `rise` number = level.height — Total height climbed.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Surface material.

### rail
Railing along a path.
`rail RL1 level=L2 path=[(0,0) (3000,0)] height=1100`
- `level` level id **required** — Level the element belongs to.
- `path` [(x,y) …] **required** — Polyline.
- `height` number = 1100 — Height above the level.
- `base` number = 0 — Offset from the level.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = darkmetal — Surface material.

### block
Free prism for anything without its own kind: chimneys, benches, planters, context massing.
`block BK1 level=L1 boundary=[(0,0) (900,0) (900,450) (0,450)] height=420 material=stone`
- `level` level id **required** — Level the element belongs to.
- `boundary` [(x,y) …] **required** — Outline.
- `height` number = 1000 — Height.
- `base` number = 0 — Offset of the bottom from the level.
- `material` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = white — Surface material.

### room
Names the enclosed space that contains `at`. Boundary and area are derived from the walls.
`room LDK "Living" level=L1 at=(3000,2500) use=ldk`
- `level` level id **required** — Level the element belongs to.
- `at` (x,y) **required** — Any point inside.
- `use` living|dining|kitchen|ldk|bedroom|japanese|study|bath|washroom|toilet|entrance|corridor|closet|stairs|garage|terrace|office|meeting|shop|void|other = other — Use. Drives habitability checks.
- `ceiling` number = level.ceiling — Ceiling height.
- `floor` plaster|white|wood|cedar|darkwood|concrete|brick|stone|tile|metal|darkmetal|glass|tatami|fabric|leather|grass|gravel|water|black|accent = wood — Floor finish.

### item
Furniture, fixture, plant or car. At rotation 0 its back faces +Y and its front faces -Y.
`item I1 level=L1 type=sofa at=(2000,1200) rotation=180`
- `level` level id **required** — Level the element belongs to.
- `type` bed|double_bed|sofa|table|round_table|chair|desk|kitchen|island|fridge|toilet|bath|basin|washer|tv|shelf|closet|plant|tree|car|person **required** — What it is.
- `at` (x,y) **required** — Centre.
- `rotation` number = 0 — Degrees CCW.
- `width` number = 0 — 0 = typical size.
- `depth` number = 0 — 0 = typical size.
- `height` number = 0 — 0 = typical size.
- `base` number = 0 — Offset from the level.

### note
Review comment pinned to an element or point. How people and agents talk about the model.
`note N1 about=W1 author="Aki" text="Can this wall go?"`
- `about` id — Element the note is about.
- `level` level id — Level, when pinned to a point.
- `at` (x,y) — Point, when not about an element.
- `author` "text" — Who wrote it.
- `text` "text" **required** — Message.
- `status` open|resolved = open — State.


# Checks
error = wrong or not allowed, warning = probably wrong, info = worth knowing. Many findings carry a `fix:` script you can pass to `edit`; `check fix=true` applies them all.
E001 syntax · E002 evaluation (unknown ids, cycles, types)
G101 degenerate wall · G102 overlapping walls · G103 wall end just misses another wall · G104 opening outside its wall · G105 openings overlap · G106 opening higher than wall · G107 wall runs into an opening
G108 room not enclosed · G109 several rooms in one space · G110 enclosed space without room · G111 item in wall · G112 items overlap · G113 item blocks a door · G114 bad outline · G115 roof shape · G116 storey heights disagree · G117 stair does not arrive · G118 stair hits wall · G119 ceiling too high · G120 outside the site
A201 no entrance · A202 unreachable room · A203 narrow corridor · A204 narrow door · A205 habitable room without window · A206 stair comfort
rules=jp adds: J301 daylight 1/7 · J302 ventilation 1/20 · J303 ceiling 2100 · J304 stair dimensions · J305 coverage · J306 floor area ratio · J307 distance to boundary · J309 railing height
The J checks are simplified pre-checks, not a compliance review: say so when you report on them.
