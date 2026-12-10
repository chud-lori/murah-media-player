// swift-tools-version:6.0
import PackageDescription

// Homebrew prefix on Apple Silicon; libmpv and FFmpeg come from `brew install mpv`.
let brew = "/opt/homebrew"
let brewHeaders: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I\(brew)/include"])]
let brewLibs: [LinkerSetting] = [.unsafeFlags(["-L\(brew)/lib"])]

let package = Package(
    name: "MurahPlayer",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CMPV", path: "Sources/CMPV"),
        .systemLibrary(name: "CFFmpeg", path: "Sources/CFFmpeg"),
        .target(
            name: "MurahCore",
            dependencies: ["CMPV", "CFFmpeg"],
            swiftSettings: brewHeaders + [.unsafeFlags(["-Xcc", "-DGL_SILENCE_DEPRECATION"])],
            linkerSettings: brewLibs
        ),
        .executableTarget(
            name: "MurahPlayer",
            dependencies: ["MurahCore"],
            swiftSettings: brewHeaders + [.unsafeFlags(["-Xcc", "-DGL_SILENCE_DEPRECATION"])],
            linkerSettings: brewLibs
        ),
        .testTarget(
            name: "MurahCoreTests",
            dependencies: ["MurahCore"],
            swiftSettings: brewHeaders + [.unsafeFlags(["-Xcc", "-DGL_SILENCE_DEPRECATION"])],
            linkerSettings: brewLibs
        ),
    ]
)
