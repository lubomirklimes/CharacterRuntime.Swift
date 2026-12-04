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
- `CharacterRuntimeApple`: Core Graphics frame images (pixel-exact, nearest-neighbor), AVAudioEngine audio (including encoded MP3
  recorded speech), an AVSpeechSynthesizer speech provider and `CharacterHost`, a main-thread host with asynchronous requests.

Optional products (ACS-only and runtime-only consumers do not need them):

- `CharacterRuntimeScript`: CharacterScript 1.0, a statically typed BASIC for scripting characters. Parsing, validation and
  inspection (`CharacterScript.parse`, `validate`, `inspect`), a deterministic interpreter with an SDK-level debugger, and
  `ScriptHost`, which runs scripts on the runtime's logical clock (characters, host objects, events, `Parallel`).
- `CharacterRuntimePack`: CharacterPack 1.0 packages (a restricted ZIP profile with a JSON manifest): opening from a URL, `Data` or
  `FileHandle` without extracting, lazy resource reading, localization, integrity checks and three validation levels. DEFLATE
  entries are inflated with the system zlib.
- `CharacterRuntimeScriptPack`: the bridge between the two: `ScriptPackChecker` for deep package validation and `PackScripts`
  for running a package's scripts with its characters and resources.

The runtime also implements the extensions R1–R3: timed waits (`wait(milliseconds:)`), the exact scheduling query
`nextDueTime()` and recorded speech from encoded audio with a declared duration (`speak(_:audio:)`).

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

Running a CharacterScript headlessly:

```swift
import CharacterRuntimeScript

let parsed = CharacterScript.parse("""
    Version 1.0
    Event Done(ByVal Message As String)
    Public Sub Main()
        Sleep 500
        RaiseEvent Done("Hello from CharacterScript " & CStr(2 ^ 10))
    End Sub
    """)
let clock = ManualClock()
let agents = AgentHost(clock: clock)
let host = try ScriptHost(agentHost: agents, clock: clock)
let instance = try host.createInstance(parsed.tree!).get()
instance.onEventRaised = { event in print(event.arguments[0].stringValue!) }
_ = try instance.run("Main").get()
try host.advance(to: 1_000)
try host.dispose()
```

Opening a package and running its script:

```swift
import CharacterRuntimeScriptPack

let opened = try CharacterPack.open(contentsOf: packageURL)
guard let pack = opened.pack else { throw opened.error! }
print(try pack.validate(.deep, scriptChecker: ScriptPackChecker()).result)   // valid, invalid or validUnchecked
let script = try PackScripts.loadScript(pack, id: "intro")
let instance = try script.createInstance(on: host).instance!
_ = try instance.run().get()
```

Headless and deterministic use goes through `CharacterAgent` with a `ManualClock`: submit requests (`play`, `show`, `speak`,
`moveTo`, `wait(for:)`, …), call `advance(to:)` and read `currentFrame`, `composeFrame()` and the returned events.

## Build and test

```
git clone --recurse-submodules https://github.com/lubomirklimes/CharacterRuntime.Swift.git
swift build
swift test
swift build -c release
swift run -c release characterruntime-conformance --suite conformance --set all --vectors
```

The tests use Swift Testing. With only the Command Line Tools selected, run them with Xcode's toolchain:
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`.

The Apple platform tests are deterministic (offline audio rendering, no output device or speech service). A few native integration
tests use the machine's real-time audio output and speech services: they run on macOS and devices, report a missing capability and
pass; `CHARACTERRUNTIME_REQUIRE_AUDIO=1` and `CHARACTERRUNTIME_REQUIRE_SPEECH=1` make it a failure. On the iOS Simulator they are
skipped unless `CHARACTERRUNTIME_NATIVE_TESTS=1` (or a `REQUIRE` variable) is set; xcodebuild passes these to the test process with the
`TEST_RUNNER_` prefix:

```
TEST_RUNNER_CHARACTERRUNTIME_NATIVE_TESTS=1 xcodebuild -scheme CharacterRuntime-Package \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro,arch=arm64' -only-testing:CharacterRuntimeAppleTests test
```

`characterruntime-conformance` executes the runtime, CharacterScript and CharacterPack suites of the `conformance/` submodule
natively in Swift (`--set runtime|script|pack|all`; script-run fixtures at all four advance granularities) and prints each suite
digest, which must equal the manifest's `suiteSha256`; `--vectors` checks the shared math and random reference vectors bit for bit.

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

CharacterRuntime.Swift is licensed under the [MIT License](LICENSE). The deterministic mathematics is derived from fdlibm 5.3 and the
case mapping from the Unicode Character Database; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
