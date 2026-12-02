# CharacterRuntime.Swift

A native Swift runtime for animated characters in the Microsoft Agent ACS format. It reads character files, schedules animation
requests deterministically, composes frames, plays sounds and drives speech, word balloons and lip-sync. It is the Swift
implementation of CharacterRuntime, with behavior equivalent to CharacterRuntime.NET and verified by the shared
[CharacterRuntime.Conformance](https://github.com/lubomirklimes/CharacterRuntime.Conformance) suite.

## Modules

- `CharacterRuntimeAcs`: ACS 2.x and ACS 1.5 (versions 1.30 and 1.31) parsing, LZ image decompression, palettes, mouth records and
  sound decoding (PCM, Microsoft and IMA ADPCM, G.711, IEEE float; MPEG Layer-3 is validated and decoded by the platform).
- `CharacterRuntimeCore`: the deterministic request scheduler, agents and hosts, idle behavior, movement, gestures, speech scheduling,
  balloons, lip-sync, typed events and bounded image and frame caches. Foundation only.
- `CharacterRuntimeApple`: Core Graphics frame images (pixel-exact, nearest-neighbor), AVAudioEngine audio, an AVSpeechSynthesizer
  speech provider and `CharacterHost`, a main-thread host with asynchronous requests.

## Platforms

SDK: macOS 13 and iOS 16 (iPhone and iPad) or later, with Swift 6.0 or later (Xcode 16 or later). The reference players need
macOS 14 and iOS 17.

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/lubomirklimes/CharacterRuntime.Swift.git", exact: "0.1.0-preview.1"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "CharacterRuntime", package: "CharacterRuntime.Swift"),
        .product(name: "CharacterRuntimeApple", package: "CharacterRuntime.Swift"),
    ]),
]
```

## Example

```swift
import CharacterRuntimeApple
import CharacterRuntimeCore

@MainActor
func greet(characterURL: URL) async throws {
    let host = CharacterHost()
    let character = try await host.loadCharacter(from: characterURL)
    character.onFrame = { c in /* draw c.image, or call c.draw(in:) from your view */ }

    try await character.show()
    try await character.play("Greet")
    try await character.speak("Hello!")
    try await character.move(to: CGPoint(x: 300, y: 200))
}
```

Headless and deterministic use goes through `CharacterAgent` with a `ManualClock`: submit requests (`play`, `show`, `speak`,
`moveTo`, `wait(for:)`, …), call `advance(to:)` and read `currentFrame`, `composeFrame()` and the returned events.

## Build and test

```
git clone --recurse-submodules https://github.com/lubomirklimes/CharacterRuntime.Swift.git
swift build
swift test
swift build -c release
swift run -c release characterruntime-conformance --suite conformance
```

The tests use Swift Testing. With only the Command Line Tools selected, run them with Xcode's toolchain:
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`.

`characterruntime-conformance` executes every fixture of the `conformance/` submodule natively in Swift and prints the suite digest,
which must equal the manifest's `suiteSha256`.

## Reference players

Both players use the SDK products only and share their model and panels (`samples/Shared`).

- `samples/CharacterPlayer.macOS`: several characters on a stage (drag, click to walk, right-click to gesture), desktop mode in
  transparent windows, animation, state, speech and request controls, request sequences in the CharacterPlayer.Web format and the
  event history. Releases attach `CharacterPlayer.macOS-<version>-macos-universal.zip` (ad-hoc signed, not notarized).
- `samples/CharacterPlayer.iOS`: iPhone and iPad layouts with a touch stage (tap to walk, drag, touch and hold to gesture), file
  import through the document picker, drag and drop on iPad, and the same controls.

```
xcodebuild -project samples/CharacterPlayer.macOS/CharacterPlayer.macOS.xcodeproj -scheme CharacterPlayer -configuration Release build
xcodebuild -project samples/CharacterPlayer.iOS/CharacterPlayer.iOS.xcodeproj -scheme CharacterPlayer -destination 'generic/platform=iOS Simulator' build
```

## License

CharacterRuntime.Swift is licensed under the [MIT License](LICENSE).
