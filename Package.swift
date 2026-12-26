// swift-tools-version: 6.0
import PackageDescription

// Zero third-party dependencies, by design: `swift build` needs nothing but the
// Swift toolchain (Command Line Tools are enough, Xcode is not required).
let package = Package(
    name: "Kiwari",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KiwariCore", targets: ["KiwariCore"]),
        .library(name: "KiwariRender", targets: ["KiwariRender"]),
        .library(name: "KiwariMCP", targets: ["KiwariMCP"]),
        .executable(name: "kiwari", targets: ["kiwari"]),
        .executable(name: "KiwariApp", targets: ["KiwariApp"]),
    ],
    targets: [
        // Language, model, geometry, checks, exporters. Foundation only.
        .target(name: "KiwariCore"),
        // Metal rasteriser + path tracer, CoreGraphics plan sheets.
        .target(name: "KiwariRender", dependencies: ["KiwariCore"]),
        // Model Context Protocol server and the live link to the running app.
        .target(name: "KiwariMCP", dependencies: ["KiwariCore", "KiwariRender"]),
        // Command line: check / fmt / render / export / diff / mcp.
        .executableTarget(name: "kiwari", dependencies: ["KiwariCore", "KiwariRender", "KiwariMCP"]),
        // The macOS IDE.
        .executableTarget(name: "KiwariApp", dependencies: ["KiwariCore", "KiwariRender", "KiwariMCP"]),
        .testTarget(name: "KiwariCoreTests", dependencies: ["KiwariCore"]),
        .testTarget(name: "KiwariAppTests", dependencies: ["KiwariApp"]),
        .testTarget(name: "KiwariMCPTests", dependencies: ["KiwariMCP"]),
    ]
)
