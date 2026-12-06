// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MenuRAM",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "MenuRAM",
            path: "Sources/MenuRAM",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .unsafeFlags(["-warnings-as-errors"]),
            ]
        ),
    ]
)
