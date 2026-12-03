// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
import CharacterRuntimeCore
import CharacterRuntimeScript

/// Bit-exact verification of the shared vectors (Conformance.md §2, §12.5): `vectors/MathVectors.json` through the fdlibm port and the
/// built-in functions of CharacterScript, and `vectors/RandomVectors.json` through the runtime generator and the script generator
/// (CharacterScript.md §11.5). The vectors are not fixtures and are not part of a suite digest.
package enum ValueVectors {
    package struct Report: Sendable {
        /// One line per checked part: what was checked and the number of vectors.
        package var lines: [String] = []
        /// Every mismatch (at most 20 per part are listed).
        package var mismatches: [String] = []
        package var passed: Bool { mismatches.isEmpty }
    }

    /// Verifies every part.
    package static func verify(root: URL) throws -> Report {
        var report = Report()
        try runtimeRandom(root: root, into: &report)
        try scriptRandom(root: root, into: &report)
        try math(root: root, into: &report)
        for m in report.mismatches { report.lines.append("MISMATCH " + m) }
        return report
    }

    static func load(_ root: URL, _ name: String) throws -> CValue {
        try Canonical.parse([UInt8](try Data(contentsOf: root.appendingPathComponent("vectors/" + name))))
    }
    static func seeds(_ root: URL) throws -> [(seed: Int64, vector: CValue)] {
        guard let list = try load(root, "RandomVectors.json")["random"]?["seeds"]?.list, !list.isEmpty else {
            throw ConformanceError("vectors", "RandomVectors.json has no seeds.")
        }
        return try list.map { v in
            guard let text = v["seed"]?.string, let seed = Int64(text) else { throw ConformanceError("vectors", "A random vector has no seed.") }
            return (seed, v)
        }
    }
    static func ints(_ v: CValue, _ key: String) throws -> [Int64] {
        guard let list = v[key]?.list else { throw ConformanceError("vectors", "A random vector has no '\(key)'.") }
        return try list.map { guard let n = $0.int else { throw ConformanceError("vectors", "'\(key)' holds integers.") }; return n }
    }
    static func add(_ report: inout Report, _ part: String, _ mismatches: [String], checked: Int) {
        report.lines.append("\(part): \(checked - mismatches.count)/\(checked) vectors match")
        report.mismatches.append(contentsOf: mismatches.prefix(20).map { part + ": " + $0 })
        if mismatches.count > 20 { report.mismatches.append("\(part): … \(mismatches.count - 20) more") }
    }

    /// The runtime generator (Runtime.md §3): seeded state, `nextUInt32`, `nextPercent` and `nextInt` from fresh generators.
    package static func runtimeRandom(root: URL, into report: inout Report) throws {
        var bad = [String](), checked = 0
        for (seed, v) in try seeds(root) {
            var g = AgentRandom(seed: seed)
            let s = g.state
            checked += 1
            if try ints(v, "state") != [Int64(s.0), Int64(s.1), Int64(s.2), Int64(s.3)] { bad.append("seed \(seed): state") }
            for (i, expected) in try ints(v, "nextUInt32").enumerated() {
                checked += 1
                let got = Int64(g.nextUInt32()); if got != expected { bad.append("seed \(seed): nextUInt32[\(i)] = \(got), expected \(expected)") }
            }
            g = AgentRandom(seed: seed)
            for (i, expected) in try ints(v, "nextPercent").enumerated() {
                checked += 1
                let got = Int64(g.nextPercent()); if got != expected { bad.append("seed \(seed): nextPercent[\(i)] = \(got), expected \(expected)") }
            }
            g = AgentRandom(seed: seed)
            for pair in v["nextInt"]?.list ?? [] {
                guard let p = pair.list, p.count == 2, let bound = p[0].int, let expected = p[1].int, bound > 0, bound <= Int64(Int32.max) else {
                    throw ConformanceError("vectors", "A nextInt vector is [bound, value].")
                }
                checked += 1
                let got = Int64(g.nextInt(Int(bound))); if got != expected { bad.append("seed \(seed): nextInt(\(bound)) = \(got), expected \(expected)") }
            }
        }
        add(&report, "RandomVectors (runtime AgentRandom)", bad, checked: checked)
    }

    /// The script generator (CharacterScript.md §11.5): the runtime generator's state and words, `Randomize seed` restarting the
    /// sequence, and `Rnd` = (u >> 8) ÷ 2^24 as a Single, bit for bit.
    package static func scriptRandom(root: URL, into report: inout Report) throws {
        var bad = [String](), checked = 0
        for (seed, v) in try seeds(root) {
            let g = ScriptRandom(seed: seed)
            let s = g.state
            checked += 1
            if try ints(v, "state") != [Int64(s.0), Int64(s.1), Int64(s.2), Int64(s.3)] { bad.append("seed \(seed): state") }
            let words = try ints(v, "nextUInt32")
            for (i, expected) in words.enumerated() {
                checked += 1
                let got = Int64(g.nextUInt32()); if got != expected { bad.append("seed \(seed): nextUInt32[\(i)] = \(got), expected \(expected)") }
            }
            g.reseed(seed)
            for (i, word) in words.enumerated() {
                checked += 1
                let expected = Float(UInt32(truncatingIfNeeded: word) >> 8) / 16_777_216
                let got = g.nextSingle()
                if got.type != .single || got.singleValue?.bitPattern != expected.bitPattern {
                    bad.append("seed \(seed): Rnd[\(i)] = \(TypedValues.toTyped(got)), expected \(TypedValues.toTyped(ScriptValue.single(expected)!))")
                }
            }
        }
        add(&report, "RandomVectors (script ScriptRandom)", bad, checked: checked)
    }

    /// The fdlibm 5.3 port (§12.5): every vector bit for bit through `Fdlibm`; and every vector the built-in function accepts
    /// (`Sin`, `Cos`, `Tan`, `Atn`, `Log`, `Exp`; `^` for `pow`) gives the same bits through `Builtins` and `ScriptOperators.power`.
    package static func math(root: URL, into report: inout Report) throws {
        let file = try load(root, "MathVectors.json")
        guard file["format"]?.string == "characterscript-math-vectors/1", let functions = file["functions"]?.object else {
            throw ConformanceError("vectors", "MathVectors.json is not of format characterscript-math-vectors/1.")
        }
        for name in ["sin", "cos", "tan", "atan", "log", "exp", "pow"] {
            guard let list = functions[name]?.list, !list.isEmpty else { throw ConformanceError("vectors", "MathVectors.json has no '\(name)' vectors.") }
            var bad = [String](), builtinBad = [String](), builtinChecked = 0
            for vector in list {
                guard let text = vector.string else { throw ConformanceError("vectors", "A math vector is a string.") }
                let parts = text.split(separator: " ").map { TypedValues.bits(.string(String($0)), digits: 16) }
                guard parts.count == (name == "pow" ? 3 : 2), let resultBits = parts.last!, parts.allSatisfy({ $0 != nil }) else {
                    throw ConformanceError("vectors", "Malformed \(name) vector: \(text)")
                }
                let x = Double(bitPattern: parts[0]!)
                let y = name == "pow" ? Double(bitPattern: parts[1]!) : 0
                let r: Double
                switch name {
                case "sin": r = Fdlibm.sin(x)
                case "cos": r = Fdlibm.cos(x)
                case "tan": r = Fdlibm.tan(x)
                case "atan": r = Fdlibm.atan(x)
                case "log": r = Fdlibm.log(x)
                case "exp": r = Fdlibm.exp(x)
                default: r = Fdlibm.pow(x, y)
                }
                if r.bitPattern != resultBits { bad.append("\(text) got \(TypedValues.hex(r.bitPattern, digits: 16))") }
                // The language path: errors 5 and 6 are the callers' (CS §6.4, §11.4); every accepted argument must give the port's bits.
                guard let dx = ScriptValue.double(x), let dy = ScriptValue.double(y) else { continue }
                let value: ScriptValue?
                switch name {
                case "sin": value = try? Builtins.evaluate(.sin, [dx])
                case "cos": value = try? Builtins.evaluate(.cos, [dx])
                case "tan": value = try? Builtins.evaluate(.tan, [dx])
                case "atan": value = try? Builtins.evaluate(.atn, [dx])
                case "log": value = try? Builtins.evaluate(.log, [dx])
                case "exp": value = try? Builtins.evaluate(.exp, [dx])
                default: value = try? ScriptOperators.power(dx, dy)
                }
                guard let value else { continue }
                builtinChecked += 1
                if value.type != .double || value.doubleValue?.bitPattern != resultBits {
                    builtinBad.append("\(text) got \(TypedValues.toTyped(value))")
                }
            }
            add(&report, "MathVectors \(name) (Fdlibm)", bad, checked: list.count)
            add(&report, "MathVectors \(name) (\(name == "pow" ? "^" : "Builtins"), accepted arguments)", builtinBad, checked: builtinChecked)
        }
    }
}
