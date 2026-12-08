// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ScannerDeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ScannerDeck", targets: ["ScannerDeck"]),
        .library(name: "ScannerKit", targets: ["ScannerKit"]),
        .executable(name: "scannerdeck-mcp", targets: ["scannerdeck-mcp"]),
    ],
    targets: [
        .target(name: "ScannerKit", path: "Sources/ScannerKit"),
        .executableTarget(
            name: "ScannerDeck",
            dependencies: ["ScannerKit"],
            path: "Sources/ScannerDeck"
        ),
        // MCP server for AI tools (docs/MCP.md): logic in a library so it can be tested.
        .target(name: "ScannerDeckMCP", dependencies: ["ScannerKit"], path: "Sources/ScannerDeckMCP"),
        .executableTarget(
            name: "scannerdeck-mcp",
            dependencies: ["ScannerDeckMCP"],
            path: "Sources/scannerdeck-mcp"
        ),
        .testTarget(
            name: "ScannerDeckMCPTests",
            dependencies: ["ScannerDeckMCP"],
            path: "Tests/ScannerDeckMCPTests"
        ),
        .testTarget(
            name: "ScannerKitTests",
            dependencies: ["ScannerKit"],
            path: "Tests/ScannerKitTests"
        ),
    ]
)
