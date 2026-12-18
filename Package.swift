// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Terrarium",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "Terrarium",
            dependencies: ["SwiftTerm"],
            path: "Sources/Terrarium",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TerrariumTests",
            dependencies: ["Terrarium"],
            path: "Tests/TerrariumTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
