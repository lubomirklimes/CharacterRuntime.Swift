// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
import Foundation
@testable import CharacterRuntimeBasic

/// Short constructors and assertions for the value-system tests (CharacterScript.md §6, §11).
enum VK {
    static func B(_ v: UInt8) -> ScriptValue { .byte(v) }
    static func I(_ v: Int16) -> ScriptValue { .integer(v) }
    static func L(_ v: Int32) -> ScriptValue { .long(v) }
    static func S(_ v: Float) -> ScriptValue { .single(v)! }
    static func D(_ v: Double) -> ScriptValue { .double(v)! }
    static func T(_ v: String) -> ScriptValue { .string(v) }
    static func Bool_(_ v: Bool) -> ScriptValue { .boolean(v) }

    /// The script error number thrown by `action`, or nil (any other outcome records an issue).
    static func errorNumber(_ action: () throws -> Any) -> Int32? {
        do { _ = try action(); return nil }
        catch let e as ScriptRuntimeError { return e.number }
        catch { Issue.record("unexpected error \(error)"); return nil }
    }

    /// Asserts that the action raises the script error `number`.
    static func error(_ number: Int32, _ action: () throws -> Any, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(errorNumber(action) == number, sourceLocation: sourceLocation)
    }

    /// Asserts that the action violates the binder contract.
    static func contract(_ action: () throws -> Any, sourceLocation: SourceLocation = #_sourceLocation) {
        do { _ = try action(); Issue.record("no contract violation", sourceLocation: sourceLocation) }
        catch is ScriptValueContractViolation {}
        catch { Issue.record("unexpected error \(error)", sourceLocation: sourceLocation) }
    }

    /// Asserts type and bits (Single/Double bit patterns, so −0 differs from 0).
    static func same(_ expected: ScriptValue, _ actual: () throws -> ScriptValue, sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            let a = try actual()
            #expect(expected == a, "expected \(expected), got \(a)", sourceLocation: sourceLocation)
        } catch { Issue.record("expected \(expected), got \(error)", sourceLocation: sourceLocation) }
    }

    static func call(_ f: BuiltinFunction, _ args: ScriptValue...) throws -> ScriptValue { try Builtins.evaluate(f, args) }
    static func str(_ f: BuiltinFunction, _ args: ScriptValue...) throws -> String { try Builtins.evaluate(f, args).stringValue ?? "<not a String>" }
    static func lng(_ f: BuiltinFunction, _ args: ScriptValue...) throws -> Int32 { try Builtins.evaluate(f, args).longValue ?? Int32.min }

    static func bits(_ d: Double) -> UInt64 { d.bitPattern }
    static func bits(_ f: Float) -> UInt32 { f.bitPattern }

    /// The repository root (…/Tests/CharacterRuntimeScriptTests/Values/<file> → four levels up).
    static func repositoryRoot(_ file: String = #filePath) -> URL {
        var url = URL(fileURLWithPath: file)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    static func vectorFile(_ name: String) throws -> [String: Any] {
        let url = repositoryRoot().appendingPathComponent("conformance/vectors/\(name)")
        let data = try Data(contentsOf: url)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}

/// A deterministic SplitMix64 stream for random test inputs.
struct VKRandom {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 { ScriptRandom.splitMix64(&state) }
    mutating func int(_ range: Range<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func unit() -> Double { Double(next() >> 11) / 9007199254740992.0 }
}
