// swift-tools-version:6.2
// Recorder's manifest, not upstream's. See README.md.
import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v11)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources",
            exclude: ["SwiftTerm/Mac/README.md", "SwiftTerm/Apple/Metal/Shaders.metal", "SwiftTerm/Documentation.docc"],
            sources: ["SwiftTerm", "Generated"],
            // Upstream's warnings aren't ours to fix, and `xcodebuild -quiet` heads each one with "error:".
            swiftSettings: [.unsafeFlags(["-suppress-warnings"])]
        )
    ],
    swiftLanguageModes: [.v6]
)
