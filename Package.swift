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
        // CharacterScript: the statically typed BASIC that scripts characters (its portable core and the CharacterRuntime host).
        .library(name: "CharacterRuntimeScript", targets: ["CharacterRuntimeScript"]),
        // CharacterPack: the character package format (restricted ZIP, manifest, resources, validation).
        .library(name: "CharacterRuntimePack", targets: ["CharacterRuntimePack"]),
        // The bridge that loads and validates the scripts of a CharacterPack.
        .library(name: "CharacterRuntimeScriptPack", targets: ["CharacterRuntimeScriptPack"]),
        // Command-line runner of the shared conformance suite.
        .executable(name: "characterruntime-conformance", targets: ["characterruntime-conformance"]),
    ],
    targets: [
        .target(name: "CharacterRuntimeAcs"),
        .target(name: "CharacterRuntimeCore", dependencies: ["CharacterRuntimeAcs"]),
        .target(name: "CharacterRuntimeApple", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore"]),
        // The portable BASIC core of CharacterScript (syntax, binding, values, interpreter). No CharacterRuntime dependency: it is
        // re-exported by CharacterRuntimeScript, which adds the runtime host.
        .target(name: "CharacterRuntimeBasic"),
        .target(name: "CharacterRuntimeScript", dependencies: ["CharacterRuntimeBasic", "CharacterRuntimeCore"]),
        // The system zlib (raw DEFLATE inflation of CharacterPack entries).
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(name: "CharacterRuntimePack", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CZlib"]),
        .target(name: "CharacterRuntimeScriptPack", dependencies: ["CharacterRuntimeScript", "CharacterRuntimePack"]),
        .target(name: "CharacterRuntimeConformance",
                dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeScript", "CharacterRuntimePack", "CharacterRuntimeScriptPack"]),
        .executableTarget(name: "characterruntime-conformance", dependencies: ["CharacterRuntimeConformance"]),
        // Synthetic character builder shared by the tests (not a product).
        .target(name: "CharacterRuntimeTestSupport", dependencies: ["CharacterRuntimeAcs"], path: "Tests/CharacterRuntimeTestSupport"),
        .testTarget(name: "CharacterRuntimeAcsTests", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeCoreTests", dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeAppleTests",
                    dependencies: ["CharacterRuntimeAcs", "CharacterRuntimeCore", "CharacterRuntimeApple", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeScriptTests",
                    dependencies: ["CharacterRuntimeBasic", "CharacterRuntimeScript", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimePackTests", dependencies: ["CharacterRuntimePack", "CharacterRuntimeCore", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeScriptPackTests",
                    dependencies: ["CharacterRuntimeScriptPack", "CharacterRuntimeScript", "CharacterRuntimePack", "CharacterRuntimeTestSupport"]),
        .testTarget(name: "CharacterRuntimeConformanceTests", dependencies: ["CharacterRuntimeConformance", "CharacterRuntimeAcs", "CharacterRuntimeCore"]),
    ],
    swiftLanguageModes: [.v5]
)
