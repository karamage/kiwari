/// Starting points.
public enum Templates {
    public static let empty = """
    project "Untitled" rules=general

    level L1 "1F" elevation=0 height=2800 ceiling=2400

    """
    public static let starter = """
    # One line per element. Millimetres. Change `ken` and the house follows.
    project "Tiny House" rules=jp

    param ken = 1820 min=1600 max=2100 step=10 "one bay"

    site boundary=[(-3000,-3500) (ken*4+3000,-3500) (ken*4+3000,ken*3+2500) (-3000,ken*3+2500)] coverage=60 far=200
    level L1 "1F" elevation=450 height=2600 ceiling=2400

    wall S level=L1 from=(0,0) to=(ken*4,0) type=exterior thickness=150
    wall E level=L1 from=(ken*4,0) to=(ken*4,ken*3) type=exterior thickness=150 top=roof
    wall N level=L1 from=(ken*4,ken*3) to=(0,ken*3) type=exterior thickness=150
    wall W level=L1 from=(0,ken*3) to=(0,0) type=exterior thickness=150 top=roof
    wall P1 level=L1 from=(ken*2.5,0) to=(ken*2.5,ken*3)
    wall P2 level=L1 from=(ken*2.5,ken*2) to=(ken*4,ken*2)

    door D1 "Entrance" in=N at=ken*2 width=900 height=2100 side=right material=darkwood
    door D2 in=P1 at=ken*1.5 width=800
    door D3 in=P1 at=ken*2.5 width=750 type=sliding
    window WN1 in=S at=ken*1.25 width=2560 height=2100 sill=0
    window WN2 in=S at=ken*3.25 width=1650 height=1100 sill=900
    window WN3 in=E at=ken*2.5 width=740 height=700 sill=1300 type=casement

    slab F0 level=L1 boundary=[(0,0) (ken*4,0) (ken*4,ken*3) (0,ken*3)] thickness=450 type=foundation material=concrete offset=-20
    slab F1 level=L1 boundary=[(0,0) (ken*4,0) (ken*4,ken*3) (0,ken*3)] thickness=20
    slab DK "Engawa" level=L1 boundary=[(0,0) (0,-1200) (ken*4,-1200) (ken*4,0)] thickness=100 offset=-50 type=deck material=cedar
    roof RF level=L1 boundary=[(0,0) (ken*4,0) (ken*4,ken*3) (0,ken*3)] type=gable pitch=4 overhang=750

    room LDK "LDK" level=L1 at=(ken,ken) use=ldk
    room BR "Bedroom" level=L1 at=(ken*3,ken) use=bedroom
    room BATH "Bath" level=L1 at=(ken*3,ken*2.5) use=bath floor=tile

    """
}
