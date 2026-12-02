// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
//
// characterruntime-conformance [--suite <dir>] [--filter <prefix>] [--result <file>] [--full] [--verbose]
// Runs the shared conformance suite natively in Swift and prints the suite digest. Exit code 0 when every fixture passes and the digest
// equals the manifest's suiteSha256.

import Foundation
import CharacterRuntimeConformance

var suite = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("conformance")
var filter: String?
var resultPath: String?
var full = false, verbose = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--suite": suite = URL(fileURLWithPath: arguments.next() ?? ".")
    case "--filter": filter = arguments.next()
    case "--result": resultPath = arguments.next()
    case "--full": full = true
    case "--verbose": verbose = true
    default:
        FileHandle.standardError.write(Data("usage: characterruntime-conformance [--suite <dir>] [--filter <prefix>] [--result <file>] [--full] [--verbose]\n".utf8))
        exit(2)
    }
}

do {
    let start = Date()
    let result = try ConformanceRunner.runSuite(root: suite, filter: filter.map { prefix in { $0.hasPrefix(prefix) } })
    let manifest = try ConformanceManifest.parse([UInt8](try Data(contentsOf: suite.appendingPathComponent("manifest.json"))))
    for f in result.fixtures where !f.pass || verbose {
        print("\(f.pass ? "PASS" : "FAIL") \(f.id)" + (f.difference.map { "  \($0)" } ?? ""))
    }
    print("\(result.passed)/\(result.fixtures.count) fixtures passed in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
    print("suiteSha256          \(result.suiteSha256)")
    print("expectedSuiteSha256  \(result.expectedSuiteSha256)")
    print("manifest suiteSha256 \(manifest.suiteSha256)")
    if let resultPath { try Data(result.json(full: full).utf8).write(to: URL(fileURLWithPath: resultPath)) }
    let complete = filter == nil
    let conforms = result.failed == 0 && (!complete || result.suiteSha256 == manifest.suiteSha256)
    print(conforms ? (complete ? "CONFORMS" : "PASSED (filtered run)") : "DOES NOT CONFORM")
    exit(conforms ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(2)
}
