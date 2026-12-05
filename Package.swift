// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ScannerDeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ScannerDeck", targets: ["ScannerDeck"]),
        .library(name: "ScannerKit", targets: ["ScannerKit"]),
    ],
    targets: [
        .target(name: "ScannerKit", path: "Sources/ScannerKit"),
        .executableTarget(
            name: "ScannerDeck",
            dependencies: ["ScannerKit"],
            path: "Sources/ScannerDeck"
        ),
        .testTarget(
            name: "ScannerKitTests",
            dependencies: ["ScannerKit"],
            path: "Tests/ScannerKitTests"
        ),
    ]
)
