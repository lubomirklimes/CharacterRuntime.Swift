// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///The language review resolutions of DECISIONS.md §M (M.1–M.3, M.6–M.8).
@Suite struct ExecReviewResolutionTests
{
    // (the .NET case with a host interface type needs the example environment and is covered there)
    @Test(arguments: [("Optional ByVal c As Character = Nothing", "O"), ("Optional c As Character = Nothing", "O"),
                      ("Optional ByVal c As Character = Nothing", "O Nothing"), ("Optional ByVal c As Resource = Nothing", "O")])
    func m1_OmittedObjectOptional_IsNothing(_ parameter: String, _ call: String) throws {
        let host = ExecTestHost()
        let (_, e) = try Exec.start(Exec.outEvent + "Sub O(\(parameter))\n    RaiseEvent Out(CStr(c Is Nothing))\nEnd Sub\nPublic Sub Main()\n    \(call)\nEnd Sub\n", host)
        #expect(e.status == .completed)
        #expect(host.out == ["Out True"])
    }

    @Test
    func m1_EntryOptionalScalarDefault() throws
    {
        var r = try Exec.eval(Exec.outEvent + "Public Sub Main(Optional ByVal n As Long = 3)\n    RaiseEvent Out(\"n=\" & n)\nEnd Sub\n")
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["n=3"])
    }

    @Test
    func m2_LoweredStringLength_AppliesToLiteralsAndFoldedConstants() throws
    {
        var limits = Exec.limits { $0.maxStringLength = 5 }
        var r = try Exec.evalMain("Dim S As String\nOn Error Resume Next\nS = \"abc\" & \"def\"\nRaiseEvent Out(CStr(Err.number) & \"|\" & S)", limits: limits)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["14|"])
        r = try Exec.evalMain("Dim S As String\nOn Error Resume Next\nS = \"abcdef\"\nRaiseEvent Out(CStr(Err.number))", limits: limits)
        #expect(r.out == ["14"])
        r = try Exec.evalMain("Dim S As String\nS = \"abcde\"\nRaiseEvent Out(S)", limits: limits)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["abcde"])
    }

    @Test
    func m3_TrailingColonAllowed_LeadingColonUnexpected() throws
    {
        var r = try Exec.evalMain("Dim X As Long\nX = 1:\nRaiseEvent Out(CStr(X)):")
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1"])
    }

    @Test
    func m6_LocksStayHeldWhileHandlerRuns_HandlerErrorPropagates() throws
    {
        var r = try Exec.evalMain(#"""
            ReDim A(1 To 3)
            On Error Resume Next
            Work
            RaiseEvent Out("caller " & CStr(Err.number))
            Err.Clear
            ReDim A(1)
            RaiseEvent Out("free " & CStr(Err.number) & " " & CStr(UBound(A)))
            """#, #"""
            Type Cell
                V As Long
            End Type
            Dim A() As Cell
            Sub Work()
                On Error GoTo H
                With A(2)
                    .V = 1 \ 0
                End With
                Exit Sub
            H:
                ReDim A(5)
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        // the handler runs while the With reference still locks A: ReDim is error 10 and propagates to the caller
        #expect(r.out == ["caller 10", "free 0 1"])
        #expect(r.errors.map { "\($0.number) \($0.handled)" } == ["11 true", "10 true"])
    }

    @Test
    func m7_BranchStartsWithClearedErr() throws
    {
        var r = try Exec.evalMain(#"""
            On Error Resume Next
            Err.Raise 20001
            Parallel
            Branch
                RaiseEvent Out("a " & CStr(Err.number))
            Branch
                RaiseEvent Out("b " & CStr(Err.number))
            End Parallel
            RaiseEvent Out("main " & CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["a 0", "b 0", "main 20001"])
    }

    @Test
    func m8_ArrayAssignmentToFixedArrayParameter_IsError10() throws
    {
        var r = try Exec.evalMain(#"""
            Dim F(1 To 2) As Long
            F(1) = 7
            On Error Resume Next
            Copy F
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(F)) & " " & CStr(F(1)))
            """#, #"""
            Sub Copy(V() As Long)
                Dim D() As Long
                ReDim D(1 To 5)
                V = D
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["10 2 7"])
    }
}
