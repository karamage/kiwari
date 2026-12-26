# Architecture

```
KiwariCore      language, model, derived geometry, checks, edits, exporters (Foundation only)
KiwariRender    Metal rasteriser and path tracer, CoreGraphics plans and PDF sheets
KiwariMCP       MCP server, tools, live link to the app
kiwari          command line
KiwariApp       the macOS editor
```

There are no third-party packages. Shaders are compiled from strings at run time, so the Metal toolchain that ships with Xcode is not needed.

## From text to building

```
source ──parse──▶ Document ──evaluate──▶ Building ──derive──▶ Compiled ──▶ plan, solids, checks, reports, exports
                     ▲
                     └── EditScript (people, quick fixes and agents)
```

- **Document** (`Language/`) keeps the source form of every value, plus comments. Saving a file you did not change gives back the same text.
- **Building** (`Model/`) holds typed elements with all expressions evaluated. An element that fails to evaluate becomes a diagnostic; the others still work.
- **Compiled** (`Derive/`) adds what follows from the elements: wall joints, room outlines, roof planes, stair steps. It is a value. Every edit builds a new one from scratch, which takes about 20 ms for the example house in a debug build, so there is no incremental state to go stale.

### Rooms

`Topology.swift` splits wall centrelines where they meet, walks the resulting planar graph to find its faces, and offsets each side by half the thickness of its wall. A `room` is a point; its outline is whichever face contains it. That is why moving a wall never leaves a stale room behind.

### Polygons

`Region.swift` does union, intersection and difference by sweeping trapezoids between sorted edges. It is slower than Weiler–Atherton on huge inputs, and it has no special cases for shared edges, which buildings are full of.

## Edits, revisions, proposals

`EditScript.apply(script, to: document)` returns a new document or an error. It never applies half a script. `Workspace` keeps the history of revisions with their authors, and the open proposals. A proposal has a base and a head document, like a branch. When the main model changes, `Merge` rebases it attribute by attribute; two different values for the same attribute become a visible conflict. An element that one side edited and the other deleted is kept.

## The live link

The app listens on a Unix socket with mode 0600. `kiwari mcp` copies bytes between stdio and that socket, so an agent talks to the same `Workspace` the window shows. Without the app, the same server runs on a file.

## Rendering

The rasteriser draws solids, silhouettes and shadow maps with 4× MSAA. Section cuts count, in the stencil buffer, how many solids contain each pixel of the cutting plane, and paint those pixels. Photos use a Metal ray-tracing path tracer with sun, sky, glass and an edge-aware denoiser.

### Walking

`WalkMap` (`Derive/Walk.swift`) knows floors, obstacles and passages, and finds routes over stairs and through doors. It is a value made from `Compiled`, like everything else. `Walk` in the app moves a person through it in `tick(dt)`, without a window or GPU, so tests can run a whole tour in a second. `SceneView` only turns the result into a camera and a `RenderStyle`.

With `RenderStyle.lifelike` the rasteriser computes wood, tatami, foliage and sky from positions, so there are no texture files. Indirect light comes from `LightField`: a 20 cm grid of points that is ray traced once per model and sun position, and blended per pixel. Without hardware ray tracing it falls back to plain sky light.

## Adding a kind of element

1. Add it to `Kind` and describe it in `Schema.kinds`. The parser, inspector, completion, agent guide and language reference all read that table.
2. Add a typed struct in `Building.swift`.
3. Give it solids in `Solids.swift`, plan lines in `PlanDrawing.swift` and an entity in `IFC.swift`.
4. Add a test.
