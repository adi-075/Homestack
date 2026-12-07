// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Homestack",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Homestack",
            path: "Sources/Homestack",
            linkerSettings: [
                // Embed Info.plist so `swift run` behaves like a real menu bar app
                // (no Dock icon, loopback HTTP allowed).
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Support/Info.plist",
                ]),
            ]
        ),
    ]
)
