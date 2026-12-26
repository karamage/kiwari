# Agents and MCP

Kiwari is an MCP server. It speaks the stateless 2026-07-28 revision and the earlier `initialize` ones back to 2024-11-05.

## Connect

```sh
claude mcp add kiwari -- /path/to/kiwari mcp
codex  mcp add kiwari -- /path/to/kiwari mcp
```

Other clients:

```json
{ "mcpServers": { "kiwari": { "command": "/path/to/kiwari", "args": ["mcp"] } } }
```

The tool is inside the app at `Kiwari.app/Contents/Helpers/kiwari`. The *Connect agent* button in the status bar shows these lines with the right path filled in.

- `kiwari mcp` joins the running app. If the app is closed, the agent starts with `open` on a `.kiwari` file.
- `kiwari mcp FILE` works on that file without the app.

## Tools

| Tool | What it does |
|---|---|
| `guide` | The language, edit verbs and checks, in about two pages |
| `context` | What the person has selected, the level they are on, open notes, their feedback |
| `read` | Source of the model, or of some elements |
| `edit` | Runs an edit script and returns the new problems |
| `check` | All diagnostics, optionally applying the quick fixes |
| `render` | An image: plan, section, 3D, room interior, any eye point |
| `report` | Areas, schedules, room access, hours of sun |
| `show` | Selects elements on the person's screen with a message |
| `review` | Submits the proposal, or waits for the person's answer |
| `history` | Revisions, diffs, undo |
| `export` | IFC, DXF, GLB, USDZ, SVG, PDF, CSV, PNG |
| `open` | Opens or creates a file when no app is running |

## How the review works

1. The first `edit` from an agent starts a proposal. The window switches to it and shows each edit as it happens.
2. `review` with `action=submit` marks it ready.
3. The person accepts it all, accepts some elements, rejects it, or asks for changes. `review` with `action=wait` returns their answer.
4. If the person edits the model meanwhile, the proposal is rebased and conflicts are shown to both.

Turn off *Review edits* in the agent panel to let agents edit the model directly.

## What an agent can and cannot do

Through these tools an agent can change the open building and write exports into the folder of the open file. It cannot choose another folder, open files other than `.kiwari`, or run commands.

The agent panel in the app starts `claude` with its built-in tools switched off, so it has only the Kiwari tools. What you type, and the model data the agent reads, go to the provider of that agent. Kiwari itself makes no network connections.
