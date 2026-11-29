// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClaudeNotch",
    platforms: [.macOS(.v13)],
    targets: [
        // The notch app itself.
        .executableTarget(name: "ClaudeNotch", path: "Sources/ClaudeNotch"),
        // Tiny helper Claude Code runs for each hook event; forwards it to the app.
        .executableTarget(name: "notch-hook", path: "Sources/notch-hook"),
        // Debug tool: shows what the Claude desktop app exposes through the Accessibility API.
        .executableTarget(name: "ax-probe", path: "Sources/ax-probe"),
    ]
)
