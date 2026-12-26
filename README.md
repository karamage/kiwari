<p align="center"><img src="docs/images/icon.png" width="112" alt="Kiwari open-source macOS BIM editor icon"></p>
<h1 align="center">Kiwari</h1>
<p align="center"><b>Buildings as source code. A native macOS BIM and parametric CAD editor where people and AI agents design together.</b><br>
Swift 6 · Metal 3D · MCP server · no dependencies · <a href="https://karamage.github.io/kiwari/">Website</a> · <a href="README.ja.md">日本語</a></p>

![Kiwari macOS BIM editor reviewing an AI agent proposal in floor plan and Metal 3D](docs/images/review.png)

You ask for a change. The agent edits a **proposal**, the way it would open a pull request. You see it in plan and 3D, with additions in green, changes in amber and removals in red. You accept all of it, part of it, or send it back. Nothing touches your model until you say so.

This works because a Kiwari building is a text file:

```
param ken = 1820 "one bay" min=1600 max=2100 step=10

level L1 "1F" elevation=450 height=2600
wall  S  level=L1 from=(0,0) to=(ken*4,0) type=exterior thickness=150
window WN1 in=S at=ken*1.25 width=2560 height=2100 sill=0
room  LDK "Living" level=L1 at=(ken,ken) use=ldk
```

One element per line. Walls join by themselves, rooms find their own outline and area, stairs cut the slab above. Drag `ken` and the whole house follows. `git diff` is readable.

*Kiwari* (木割) is the proportioning system Japanese master carpenters used: fix one bay, and every other dimension follows.

## Try it

You need macOS 14 or later and the Swift 6 toolchain (developed and tested with 6.3 on macOS 26). Command Line Tools are enough; Xcode is not required.

```sh
git clone https://github.com/karamage/kiwari.git && cd kiwari
Scripts/bundle.sh && open dist/Kiwari.app
```

The built-in agent panel drives the [Claude Code](https://claude.com/claude-code) CLI you already have, using your own sign-in. Any other MCP client works too:

```sh
claude mcp add kiwari -- "$PWD/dist/Kiwari.app/Contents/Helpers/kiwari" mcp
codex  mcp add kiwari -- "$PWD/dist/Kiwari.app/Contents/Helpers/kiwari" mcp
```

With the app open, agents join the window you are looking at, through a Unix socket only your user can open. With the app closed, `kiwari mcp house.kiwari` edits the file directly.

## What makes it different

**One way to edit.** Dragging a wall, clicking a quick fix and an agent's tool call all produce the same small script (`move E by=(910,0)`). Every change can be read, undone and attributed: blue for people, vermilion for agents.

**A compiler for buildings.** 34 checks run as you draw: a wall that stops 40 mm short of its neighbour, a door that hits the sofa, a bedroom without a window, a room nobody can reach. Many come with a fix. Agents get the same diagnostics after every edit, so they correct themselves before you look.

**Agents that can see.** The `render` tool returns plans, sections, 3D views and room interiors as images. `context` tells the agent what you have selected, so "make *this* wider" works. `show` lets it point at things on your screen.

**Expressions survive the mouse.** Snap a new wall to a corner written `(ken*4,0)` and the new wall says `(ken*4,0)` too.

## Walk through the plan

<p><img src="docs/images/walk-model.png" width="49%" alt="Choosing an eye-level viewpoint in a Kiwari 3D house cutaway model"> <img src="docs/images/walk.png" width="49%" alt="Eye-level Metal 3D walkthrough in Kiwari looking from the kitchen toward the garden"></p>

Can you see the garden from the kitchen? Press **Walk** (⌘4). The walls rise out of the plan, you pick a place to stand, and the camera takes you there at eye level. Walk with WASD or the arrow keys, drag to look around, click a floor or the small plan to go somewhere, or press Space for a tour. Doors open as you come near, stairs take you up, walls and furniture stop you. Edits show up around you, whether they are yours or an agent's.

Rooms are lit by the sun and sky of the date and time you choose. The trees on the horizon are only a backdrop; everything on the site is your model.

## What is in the box

| | |
|---|---|
| **Draw** | Walls, doors, windows, columns, beams, slabs, roofs (flat, shed, gable, hip), stairs, rails, rooms, furniture, notes. Snapping, typed lengths, copy between storeys |
| **See** | Live plan and Metal 3D, section and storey cuts, sun by date and time, walkthroughs at eye level, path-traced photos with hardware ray tracing |
| **Check** | Geometry, access and daylight, plus an optional simplified pre-check for the Japanese building code |
| **Export** | IFC4, DXF, USDZ, GLB, SVG, an A3 PDF drawing set, CSV schedules, PNG |
| **Automate** | `kiwari` CLI: `check`, `fix`, `fmt`, `edit`, `diff --render`, `render`, `export`, `mcp` |

<p><img src="docs/images/interior.png" width="49%" alt="Hardware ray-traced path-traced room interior rendered in Kiwari on macOS"> <img src="docs/images/section.png" width="49%" alt="Live architectural section cut of a two-storey timber house in Kiwari"></p>

## Review buildings in CI

```yaml
- run: kiwari check --strict house.kiwari
- run: kiwari diff main.kiwari house.kiwari --render diff.png
```

`check` prints `file:line: severity code: message` and exits non-zero on errors; `--strict` counts warnings too.

## Limits

Kiwari 0.1 is young. Know this before you rely on it:

- The Japanese code checks (`J…`) are simplified. They help you notice problems early. They are not a compliance review.
- It writes IFC and DXF but does not read them yet.
- Walls are straight. Hip roofs need a convex outline. There is no MEP or structural analysis.
- One person per file at a time; agents can join, other people cannot. Share through git.
- Builds are signed ad hoc, so build it yourself for now.

## Documentation

[Website](https://karamage.github.io/kiwari/) · [Language reference](docs/language.md) · [Agents and MCP](docs/mcp.md) · [Architecture](docs/architecture.md) · [Contributing](CONTRIBUTING.md)

MIT licensed.
