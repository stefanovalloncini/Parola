// swift-tools-version: 6.1
import PackageDescription

let macOSDeploymentTarget = "14.0"

let package = Package(
    name: "ParolaCore",
    platforms: [
        .macOS(macOSDeploymentTarget),
        .iOS(.v17),
    ],
    products: [
        .library(name: "ParolaCore", targets: ["ParolaCore"]),
        .library(name: "ParolaDictation", targets: ["ParolaDictation"]),
        .library(name: "ParolaSpeech", targets: ["ParolaSpeech"]),
        .library(name: "ParolaLlama", targets: ["ParolaLlama"]),
        .library(name: "ParolaMCP", targets: ["ParolaMCP"]),
        .library(name: "ScenarioKit", targets: ["ScenarioKit"]),
        .library(name: "ParolaTestSupport", targets: ["ParolaTestSupport"]),
        .executable(name: "parola", targets: ["parola"]),
        .executable(name: "parola-mcp", targets: ["parola-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: ["TTS", "Diarizer"]),
        .package(url: "https://github.com/pointfreeco/swift-clocks.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "ParolaCore",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "SpeakerKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Clocks", package: "swift-clocks"),
            ],
            resources: [.process("Resources")]
        ),
        .target(
            name: "ParolaDictation",
            dependencies: [
                "ParolaCore",
                .product(name: "Clocks", package: "swift-clocks"),
            ]
        ),
        .target(
            name: "ParolaSpeech",
            dependencies: [
                "ParolaCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            resources: [.copy("Resources/Previews")]
        ),
        .target(
            name: "ParolaMCP",
            dependencies: ["ParolaCore"]
        ),
        .target(
            name: "ParolaLlama",
            dependencies: [
                "ParolaCore",
                .target(name: "llama", condition: .when(platforms: [.macOS])),
            ]
        ),
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13304/llama-b13304-xcframework.zip",
            checksum: "3ebaf0c09aef6263a23a902cc6c4101692b62cb74fcde3f06d42db7d6059321d"
        ),
        .target(
            name: "ScenarioKit",
            path: "Sources/ScenarioKit"
        ),
        .target(
            name: "ParolaTestSupport",
            path: "Tests/Support/ParolaTestSupport"
        ),
        .executableTarget(
            name: "parola",
            dependencies: [
                "ParolaCore",
                "ParolaDictation",
                "ParolaMCP",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            linkerSettings: translationSDKStamp,
            plugins: ["BuildStamp"]
        ),
        .executableTarget(
            name: "parola-mcp",
            dependencies: ["ParolaCore", "ParolaMCP"],
            linkerSettings: translationSDKStamp,
            plugins: ["BuildStamp"]
        ),
        .plugin(name: "BuildStamp", capability: .buildTool()),
        .testTarget(
            name: "ParolaCoreTests",
            dependencies: [
                "ParolaCore",
                "ParolaDictation",
                "ParolaTestSupport",
                .product(name: "Clocks", package: "swift-clocks"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            resources: [
                .process("Resources/sample.srt"),
                .process("Resources/sample.vtt"),
                .process("Resources/sample-crlf.srt"),
                .process("Resources/transcript-v1.json"),
                .process("Resources/transcript-legacy.json"),
                .copy("Resources/tiny.parola"),
                .copy("Resources/oversized-aac-packet.m4a"),
                .copy("Resources/oversized-aac-packet.mp4"),
                .copy("Resources/tiny.webm"),
                .copy("Resources/expected"),
                .copy("Resources/export-golden"),
                .copy("Resources/caption-golden"),
                .copy("Resources/obsidian-golden"),
            ]
        ),
        .testTarget(
            name: "ParolaCLITests",
            dependencies: ["ParolaCore", "ParolaTestSupport", "parola"]
        ),
        .testTarget(
            name: "ParolaSpeechTests",
            dependencies: [
                "ParolaSpeech",
                "ParolaCore",
                "ParolaTestSupport",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "ParolaMCPTests",
            dependencies: ["ParolaMCP"]
        ),
        .testTarget(
            name: "ParolaLlamaTests",
            dependencies: ["ParolaLlama", "ParolaCore"]
        ),
        .testTarget(
            name: "ScenarioTests",
            dependencies: ["ScenarioKit"],
            path: "Tests/ScenarioTests"
        ),
    ]
)

// SwiftPM links the tools with the deployment target as their SDK version, and Translation reports every downloaded pair as missing to a binary linked before the macOS 26.4 SDK.
var translationSDKStamp: [LinkerSetting] {
    [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", macOSDeploymentTarget, "-Xlinker", "26.4"], .when(platforms: [.macOS]))]
}
