// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "CodexUsageBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "CodexUsageBar", targets: ["CodexUsageBar"])
    ],
    targets: [
        .target(
            name: "CodexUsageCore",
            path: "Sources/CodexUsageCore"
        ),
        .executableTarget(
            name: "CodexUsageBar",
            dependencies: ["CodexUsageCore"],
            path: "Sources/CodexUsageBar"
        ),
        .executableTarget(
            name: "CodexCreditsBridge",
            dependencies: ["CodexUsageCore"],
            path: "Sources/CodexCreditsBridge"
        ),
        .executableTarget(
            name: "CodexUsageCoreSelfTest",
            dependencies: ["CodexUsageCore"],
            path: "Tests/CodexUsageCoreSelfTest"
        )
    ],
    swiftLanguageVersions: [.v5]
)
