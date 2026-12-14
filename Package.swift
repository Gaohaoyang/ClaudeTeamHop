// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ClaudeTeamHop",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "ClaudeTeamHop", path: "Sources/ClaudeTeamHop"),
        .testTarget(name: "ClaudeTeamHopTests", dependencies: ["ClaudeTeamHop"], path: "Tests/ClaudeTeamHopTests")
    ],
    swiftLanguageModes: [.v5]
)
