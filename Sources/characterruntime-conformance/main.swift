// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
//
// characterruntime-conformance [--suite <repo>] [--set runtime|script|pack|all|none] [--filter <prefix>] [--result <file>] [--result-dir <dir>]
//                              [--full] [--verbose] [--failures <n>] [--expect <suite>=<sha256>]... [--expect-baseline <name>=<sha256>]...
//                              [--vectors]
// Runs the shared conformance suites natively in Swift (Conformance.md §8, §11, §12). --suite is the conformance repository (the folder
// that holds manifest.json, script/ and pack/; default ./conformance). --set selects the suites: one name, a comma-separated list, all,
// or none (with --vectors); default runtime. For each suite it prints the failing fixtures (the first --failures, default 20; --verbose
// prints every fixture), the pass counts per group, the actual, expected and manifest digests and every baseline. --expect pins a
// suite's digest (the manifest's, and the actual one on a complete run); --expect-baseline pins a baseline's. --result writes the
// result file of a single suite, --result-dir writes <suite>-result.json per suite. --vectors also verifies vectors/MathVectors.json
// and vectors/RandomVectors.json bit for bit. Exit code 0 when everything selected conforms, 1 when a fixture fails, a digest differs
// or a vector does not match, 2 for a usage or repository error.

import Foundation
import CharacterRuntimeConformance

let usage = """
    usage: characterruntime-conformance [--suite <repo>] [--set runtime|script|pack|all|none] [--filter <prefix>] [--result <file>]
                                        [--result-dir <dir>] [--full] [--verbose] [--failures <n>] [--expect <suite>=<sha256>]...
                                        [--expect-baseline <name>=<sha256>]... [--vectors]

    """
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(2) }
func pair(_ text: String?) -> (String, String) {
    guard let text, let eq = text.firstIndex(of: "=") else { fail("expected <name>=<sha256>\n" + usage) }
    return (String(text[..<eq]), String(text[text.index(after: eq)...]))
}

var repository = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("conformance")
var suites: [ConformanceSuite] = [.runtime]
var filter: String?
var resultPath: String?, resultDirectory: String?
var full = false, verbose = false, vectors = false
var maxFailures = 20
var expected = [String: String](), expectedBaselines = [String: String]()
var arguments = CommandLine.arguments.dropFirst().makeIterator()
func value() -> String { if let v = arguments.next() { return v }; fail(usage) }
while let argument = arguments.next() {
    switch argument {
    case "--suite": repository = URL(fileURLWithPath: value())
    case "--set":
        let name = value()
        if name == "all" { suites = ConformanceSuite.all }
        else if name == "none" { suites = [] }
        else { suites = name.split(separator: ",").map { part -> ConformanceSuite in
            if let s = ConformanceSuite.named(String(part)) { return s }
            fail("unknown suite: \(part)\n" + usage)
        } }
    case "--filter": filter = value()
    case "--result": resultPath = value()
    case "--result-dir": resultDirectory = value()
    case "--full": full = true
    case "--verbose": verbose = true
    case "--vectors": vectors = true
    case "--failures": guard let n = Int(value()), n >= 0 else { fail(usage) }; maxFailures = n
    case "--expect":
        let (name, sha) = pair(arguments.next())
        if ConformanceSuite.named(name) == nil { fail("unknown suite: \(name)\n" + usage) }
        expected[name] = sha
    case "--expect-baseline": let (name, sha) = pair(arguments.next()); expectedBaselines[name] = sha
    case "--help", "-h": print(usage); exit(0)
    default: fail(usage)
    }
}
if resultPath != nil && suites.count != 1 { fail("--result names one file; use --result-dir with several suites") }

let readFile = ConformanceRunner.fileReader(root: repository)
var conforms = true
for suite in suites {
    do {
        let start = Date()
        let result = try ConformanceRunner.runSuite(readFile: readFile, suite: suite, filter: filter.map { prefix in { $0.hasPrefix(prefix) } })
        let manifest = try ConformanceManifest.parse(try readFile(suite.manifestPath), suite: suite)
        let complete = filter == nil
        print("== \(suite.name) suite (\(suite.manifestPath))")
        var shown = 0
        for f in result.fixtures where !f.pass || verbose {
            if !f.pass && !verbose && shown == maxFailures { print("… \(result.failed - shown) more failing fixtures (--failures, --verbose)"); break }
            if !f.pass { shown += 1 }
            print("\(f.pass ? "PASS" : "FAIL") \(f.id)" + (f.difference.map { "  \($0)" } ?? ""))
        }
        print("groups: " + result.byGroup.map { "\($0.group) \($0.passed)/\($0.total)" }.joined(separator: ", "))
        print("\(suite.name): \(result.passed)/\(result.fixtures.count) fixtures passed in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        print("suiteSha256          \(result.suiteSha256)")
        print("expectedSuiteSha256  \(result.expectedSuiteSha256)")
        print("manifest suiteSha256 \(manifest.suiteSha256)")
        var ok = result.failed == 0 && (!complete || (result.suiteSha256 == manifest.suiteSha256 && result.expectedSuiteSha256 == manifest.suiteSha256))
        if let pinned = expected[suite.name] {
            let match = manifest.suiteSha256 == pinned && (!complete || result.suiteSha256 == pinned)
            print("pinned suiteSha256   \(pinned) (manifest \(manifest.suiteSha256 == pinned ? "matches" : "DIFFERS")" +
                  (complete ? ", actual \(result.suiteSha256 == pinned ? "matches" : "DIFFERS"))" : ")"))
            ok = ok && match
        }
        for b in result.baselineResults {
            print("baseline \(b.baseline.name): \(b.passed)/\(b.total) passed (manifest: \(b.baseline.fixtures)); " +
                  (b.complete ? (b.conforms ? "CONFORMS" : "DOES NOT CONFORM") : "incomplete run"))
            print("  suiteSha256          \(b.suiteSha256)")
            print("  expectedSuiteSha256  \(b.expectedSuiteSha256)")
            print("  manifest suiteSha256 \(b.baseline.suiteSha256)")
            if let pinned = expectedBaselines[b.baseline.name] {
                let match = b.baseline.suiteSha256 == pinned && (!b.complete || b.suiteSha256 == pinned)
                print("  pinned suiteSha256   \(pinned) (manifest \(b.baseline.suiteSha256 == pinned ? "matches" : "DIFFERS")" +
                      (b.complete ? ", actual \(b.suiteSha256 == pinned ? "matches" : "DIFFERS"))" : ")"))
                ok = ok && match
            }
        }
        for name in expectedBaselines.keys.sorted() where suite == .runtime && !manifest.baselines.contains(where: { $0.name == name }) {
            print("baseline \(name): not in the manifest (DIFFERS)"); ok = false
        }
        if let path = resultPath ?? resultDirectory.map({ URL(fileURLWithPath: $0).appendingPathComponent("\(suite.name)-result.json").path }) {
            try Data(result.json(full: full).utf8).write(to: URL(fileURLWithPath: path))
        }
        print("\(suite.name): " + (ok ? (complete ? "CONFORMS" : "PASSED (filtered run)") : "DOES NOT CONFORM"))
        conforms = conforms && ok
    } catch {
        FileHandle.standardError.write(Data("error: \(suite.name) suite: \(error)\n".utf8))
        exit(2)
    }
}

if vectors {
    print("== vectors")
    do {
        let report = try ValueVectors.verify(root: repository)
        for line in report.lines { print(line) }
        print("vectors: " + (report.passed ? "CONFORM" : "DO NOT CONFORM"))
        conforms = conforms && report.passed
    } catch {
        FileHandle.standardError.write(Data("error: vectors: \(error)\n".utf8))
        exit(2)
    }
}
exit(conforms ? 0 : 1)
