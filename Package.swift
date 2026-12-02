// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CharacterRuntime",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        // Portable runtime: ACS parsing and decoding, the deterministic scheduler and the runtime services.
        .library(name: "CharacterRuntime", targets: ["CharacterRuntimeAcs", "CharacterRuntimeCore"]),
        // Apple integration: Core Graphics presentation, AVFoundation audio and AVSpeechSynthesizer speech.
        .library(name: "CharacterRuntimeApple", targets: ["CharacterRuntimeApple"]),
        // Command-line runner of the shared conformance suite.
        .executable(name: "characterruntime-conformance", targets: ["characterruntime-conformance"]),
    ],
    targets: [
        .target(name: "CharacterRuntimeAcs"),
        .target(name: "CharacterRuntimeCore", dependencies: ["CharacterRuntimeAcs"]),
        .target(name: "CharacterRuntimeApple", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore"]),
        .target(name: "CharacterRuntimeConformance", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore"]),
        .executableTarget(name: "characterruntime-conformance", dependencies: ["CharacterRuntimeConformance"]),
        // Synthetic character builder shared by the tests (not a product).
        .target(name: "CharacterRuntimeTestSupport", dependencies: ["CharacterRuntimeAcs"], path: "Tests/CharacterRuntimeTestSupport"),
        .testTarget(name: "CharacterRuntimeAcsTests", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeCoreTests", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeAppleTests",
                    dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeApple", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeConformanceTests", dependencies: ["CharacterRuntimeConformance", "CharacterRuntimeAcs", "CharacterRuntimeCore"]),
    ],
    swiftLanguageModes: [.v5]
)
