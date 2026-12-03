// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeBasic

/// The interpreter's native stack use must not depend on the script (CharacterScript.md §9.8): the worst legal script — 64 frames, each
/// with blocks nested to the limit, a deep expression around the recursive call, string operations, ByRef arguments, `With` and
/// `Parallel` — runs to the same result on a 512 KiB thread as anywhere else, and error 28 comes only from the frame limit.
final class ResultBox<T>: @unchecked Sendable { var result: Result<T, Error>? }

@Suite struct ExecNativeStackTests {
    static let stackSize = 512 * 1024

    /// Runs `body` on a thread with a 512 KiB stack and waits for it.
    static func onSmallStack<T>(_ body: @escaping () throws -> T) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try body() }
            done.signal()
        }
        thread.stackSize = stackSize
        thread.start()
        done.wait()
        return try box.result!.get()
    }

    static func evalOnSmallStack(_ source: String, limits: ScriptLimits? = nil) throws -> ScriptEvalResult {
        try onSmallStack { try ScriptEvalRunner.run(source, limits: limits) }
    }

    /// `Function F(n, acc)`: `blocks` nested blocks (If, For, Do, While, With, Select alternating; optionally a Parallel whose first
    /// branch holds them), and at the innermost level an expression of nesting depth `depth` around the recursive call `F(n - 1, acc)`;
    /// the bottom frame sleeps, so the whole chain suspends and resumes.
    static func worst(_ blocks: Int, _ depth: Int, parallel: Bool) -> String {
        var sb = "Version 1.0\nEvent Out(ByVal S As String)\nType Cell\n    V As Long\nEnd Type\nDim Box As Cell\nDim Cells(1 To 4) As Cell\n"
        sb += "Function F(ByVal n As Long, acc As String) As Long\n"
        for v in 0..<32 { sb += "    Dim v\(v) As Long\n" }
        sb += "    If n = 0 Then\n        Sleep 1\n        acc = acc & \"!\"\n        F = 0\n        Exit Function\n    End If\n"
        var closers = [String]()
        var open = 0
        if parallel {
            sb += "    Parallel\n    Branch\n"
            closers.append("    Branch\n        Sleep 1\n    End Parallel\n")
            open += 2
        }
        let kinds = ["If", "For", "Do", "While", "With", "Select"]
        var b = 0
        while open < blocks {
            switch kinds[b % kinds.count] {
            case "If": sb += "If n > 0 Then\n"; closers.append("End If\n")
            case "For": sb += "For v\(b) = 1 To 1\n"; closers.append("Next\n")
            case "Do": sb += "Do While v\(b) = 0\nv\(b) = 1\n"; closers.append("Loop\n")
            case "While": sb += "While v\(b) = 0\nv\(b) = 1\n"; closers.append("Wend\n")
            case "With": sb += "With Cells(2)\n.V = .V + 1\n"; closers.append("End With\n")
            default: sb += "Select Case n Mod 2\nCase 0, 1\n"; closers.append("End Select\n")
            }
            b += 1
            open += 1
        }
        var expr = "F(n - 1, acc)"
        // each "(1 + x)" adds a parenthesized and a binary level
        var d = 2
        while d + 2 <= depth { expr = "(1 + " + expr + ")"; d += 2 }
        sb += "acc = acc & Left$(\"xy\", 1)\n"
        sb += "F = Len(acc) * 0 + " + expr + "\n"
        while let c = closers.popLast() { sb += c }
        sb += "End Function\n"
        sb += "Public Sub Main()\n    Dim s As String\n    Dim r As Long\n    r = F(63 - 1, s)\n    RaiseEvent Out(CStr(r) & \" \" & CStr(Len(s)))\nEnd Sub\n"
        return sb
    }

    /// The deepest nesting and expression depth that the parser and binder accept (the static limits of §17).
    static func worstAccepted(parallel: Bool) throws -> String {
        for blocks in stride(from: 31, to: 0, by: -1) {
            for depth in stride(from: 32, to: 2, by: -2) {
                let source = worst(blocks, depth, parallel: parallel)
                let parsed = CharacterScript.parse(source)
                guard parsed.success, let tree = parsed.tree else { continue }
                if CharacterScript.validate(tree).contains(where: { $0.isError }) { continue }
                return source
            }
        }
        throw ExecFailure(description: "No variant is accepted.")
    }

    static func expected(_ source: String) -> Int {
        // every frame adds (depth/2 - 1) ones; F(0) = 0
        let line = source.split(separator: "\n").first { $0.hasPrefix("F = Len(acc)") }!
        return 62 * (line.components(separatedBy: "(1 + ").count - 1)
    }

    @Test(arguments: [false, true])
    func worstLegalRecursion_CompletesOn512KiBStack(_ parallel: Bool) throws {
        let source = try Self.worstAccepted(parallel: parallel)
        let r = try Self.evalOnSmallStack(source)
        #expect(r.isCompleted, "\(r.summary)")
        // 62 recursive frames each append "x", the bottom appends "!"
        #expect(r.out == ["\(Self.expected(source)) 63"])
        #expect(r.errors.isEmpty)
    }

    @Test
    func frameLimit_StillError28_OnSmallStack() throws {
        let source = Self.worst(8, 16, parallel: false).replacingOccurrences(of: "r = F(63 - 1, s)", with: "r = F(63, s)")
        let r = try Self.evalOnSmallStack(source)
        #expect(r.status == "failed")
        #expect(r.error?.number == 28)
    }

    @Test
    func raisedCallDepthLimit_UsesHeapNotNativeStack() throws {
        // a host may raise the call depth to 128 frames (twice the default)
        let source = Self.worst(12, 20, parallel: false).replacingOccurrences(of: "r = F(63 - 1, s)", with: "r = F(126, s)")
        let r = try Self.evalOnSmallStack(source, limits: Exec.limits { $0.maxCallDepth = 128 })
        #expect(r.isCompleted, "\(r.summary)")
    }

    @Test
    func maxCallDepth_ErrorUnwindingAndCancellation_OnSmallStack() throws {
        // the deepest call chain a host may allow (128 frames, deep blocks around each), each with an error handler; the bottom raises, every frame
        // handles and re-raises, so the error unwinds through every frame on the heap
        let source = """
            Version 1.0
            Event Out(ByVal S As String)
            Dim Count As Long
            Function F(ByVal n As Long) As Long
                On Error GoTo H
                If n = 0 Then Err.Raise 20001
                F = F(n - 1) + 1
                Exit Function
            H:
                Count = Count + 1
                Err.Raise Err.Number
            End Function
            Public Sub Main()
                On Error Resume Next
                Dim r As Long
                r = F(126)
                RaiseEvent Out(CStr(Err.Number) & " " & CStr(Count))
            End Sub
            """
        let r = try Self.evalOnSmallStack(source, limits: Exec.limits { $0.maxCallDepth = 128 })
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["20001 127"])

        // cancellation of an execution suspended 128 frames deep releases every frame without native recursion
        let host = ExecTestHost()
        let (instance, execution) = try Self.onSmallStack { () throws -> (ScriptInstance, ScriptExecution) in
            let program = try Exec.program("""
                Function G(ByVal n As Long) As Long
                    Dim Pad(1 To 4) As String
                    Pad(1) = "abc"
                    If n = 0 Then
                        Sleep 1000
                    Else
                        G = G(n - 1)
                    End If
                End Function
                Public Sub Main()
                    Dim r As Long
                    r = G(126)
                End Sub
                """)
            let instance = try ScriptInstance.create(program, host, seed: 0, limits: Exec.limits {
                $0.maxCallDepth = 128
            }).instance!
            let execution = instance.run("Main").execution!
            try host.advance(instance, 0)
            return (instance, execution)
        }
        #expect(execution.status == .running)
        #expect(instance.account.cells > 127 * 4)
        #expect(try Self.onSmallStack { try execution.cancel() })
        #expect(execution.status == .cancelled)
        #expect(instance.account.cells == 0)
        #expect(instance.account.stringData == 0)
    }

    @Test
    func throughput_StatementsAndCallsPerSecond() throws {
        let source = """
            Version 1.0
            Function Twice(ByVal x As Long) As Long
                Twice = x * 2
            End Function
            Public Sub Main()
                Dim i As Long, s As Double, k As Long
                For i = 1 To 200000
                    s = s + Sqr(i) * 0.5
                    k = (k + Twice(i)) Mod 1000
                    If i Mod 10000 = 0 Then Sleep 1
                Next i
            End Sub
            """
        _ = try ScriptEvalRunner.run(source)   // warm-up
        let clock = ContinuousClock()
        var r: ScriptEvalResult?
        let elapsed = try clock.measure { r = try ScriptEvalRunner.run(source) }
        #expect(r?.status == "completed")
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        // per iteration: For, 2 assignments, If, and the function's assignment
        print("[throughput] \(Double(200_000 * 5) / seconds / 1e6) M statements/s, \(Double(200_000) / seconds / 1e6) M calls/s")
    }

    /// Simple statements and procedure calls separately: a loop of assignments, and a loop calling a one-statement function.
    @Test
    func throughput_SimpleStatementsAndCalls() throws {
        let statements = """
            Version 1.0
            Public Sub Main()
                Dim i As Long, k As Long, s As Double
                For i = 1 To 300000
                    k = k + 1
                    s = s + 0.5
                    If i Mod 10000 = 0 Then Sleep 1
                Next i
            End Sub
            """
        let calls = """
            Version 1.0
            Function Inc(ByVal x As Long) As Long
                Inc = x + 1
            End Function
            Public Sub Main()
                Dim i As Long, k As Long
                For i = 1 To 300000
                    k = Inc(k)
                    If i Mod 10000 = 0 Then Sleep 1
                Next i
            End Sub
            """
        let clock = ContinuousClock()
        func seconds(_ source: String) throws -> Double {
            _ = try ScriptEvalRunner.run(source)
            var r: ScriptEvalResult?
            let d = try clock.measure { r = try ScriptEvalRunner.run(source) }
            #expect(r?.status == "completed")
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        let a = try seconds(statements)
        let b = try seconds(calls)
        // per iteration: For, 2 assignments, If (4 statements); with calls: For, assignment, If, the function's assignment
        print("[throughput] simple: \(Double(300_000 * 4) / a / 1e6) M statements/s; calls: \(Double(300_000) / b / 1e6) M calls/s (\(Double(300_000 * 4) / b / 1e6) M statements/s)")
    }
}
