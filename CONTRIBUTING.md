# Contributing

```sh
swift build
Scripts/test.sh                    # all tests, also without Xcode
.build/debug/KiwariApp Examples/house.kiwari
```

Before you send a pull request:

- Add a test that fails without your change. Canvas behaviour is tested with real mouse events in `Tests/KiwariAppTests`.
- Run `kiwari check --strict` on the files in `Examples`.
- If you touched `Schema.swift` or `Guide.swift`, run `.build/debug/kiwari reference > docs/language.md`.
- User-facing text needs English and Japanese.

Two rules keep the project small. Everything that changes a building goes through `EditScript`. And there are no third-party packages.

[docs/architecture.md](docs/architecture.md) is the best place to start reading. Good first contributions: a new furniture item (`Solids.swift`, `PlanDrawing.swift`), a new check with a quick fix (`Checker.swift`), or an example building.
