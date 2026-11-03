// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClaudeNotch",
    platforms: [.macOS(.v13)],
    targets: [
        // The notch app itself.
        .executableTarget(name: "ClaudeNotch", path: "Sources/ClaudeNotch"),
        // Debug tool: shows what the Claude desktop app exposes through the Accessibility API.
        .executableTarget(name: "ax-probe", path: "Sources/ax-probe"),
    ]
)
