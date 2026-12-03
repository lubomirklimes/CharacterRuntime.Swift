// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Testing
@testable import CharacterRuntimeBasic
///Arrays, records and the storage accounting (CharacterScript.md §5.2, §5.3, §17.1).
@Suite struct ExecStorageTests
{
    let Waypoint = #"""
        Type Waypoint
            X As Long
            Y As Long
            Name As String
        End Type
        """#
    @Test
    func reDim_DefaultLowerBoundZero_Multidimensional_LBoundUBound() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A() As Long
            ReDim A(3)
            RaiseEvent Out(CStr(LBound(A)) & " " & CStr(UBound(A)))
            ReDim A(1 To 2, -1 To 4)
            A(2, 4) = 7
            RaiseEvent Out(CStr(UBound(A, 1)) & " " & CStr(LBound(A, 2)) & " " & CStr(UBound(A, 2)) & " " & CStr(A(2, 4)))
            On Error Resume Next
            RaiseEvent Out(CStr(UBound(A, 3)))
            RaiseEvent Out(CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["0 3", "2 -1 4 7", "9"])
    }

    @Test
    func reDim_MoreThanEightDimensions_IsError9_ArrayUnchanged() throws
    {
        // decision I.6: run-time error 9
        let r = try Exec.evalMain(#"""
            Dim A() As Long
            ReDim A(2)
            A(1) = 4
            On Error Resume Next
            ReDim A(1, 1, 1, 1, 1, 1, 1, 1, 1)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A)) & " " & CStr(A(1)))
            Err.Clear
            ReDim A(1, 1, 1, 1, 1, 1, 1, 1)
            RaiseEvent Out(CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["9 2 4", "0"])
    }

    @Test
    func reDim_OrderOfChecks_BoundsThen9Then7() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A() As Long
            On Error Resume Next
            ReDim A(5 To 4)
            RaiseEvent Out(CStr(Err.number)): Err.Clear
            ReDim A(1000000)
            RaiseEvent Out(CStr(Err.number)): Err.Clear
            ReDim A(999999)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A))): Err.Clear
            ReDim A(1 To 70000, 1 To 70000)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A))): Err.Clear
            ReDim A(CInt(40000))
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A))): Err.Clear
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        // per-array limit 1,000,000 elements (overflow-free product); the bound expression's own error 6 comes first
        #expect(r.out == ["9", "7", "0 999999", "7 999999", "6 999999"])
    }

    @Test
    func reDimPreserve_KeepsCommonTuples_OnlyLastUpperMayChange() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A() As Long, I As Long, J As Long, S As String
            ReDim A(1 To 2, 1 To 3)
            For I = 1 To 2
                For J = 1 To 3
                    A(I, J) = I * 10 + J
                Next
            Next
            ReDim Preserve A(1 To 2, 1 To 4)
            For I = 1 To 2
                For J = 1 To 4
                    S = S & CStr(A(I, J)) & " "
                Next
            Next
            RaiseEvent Out(S)
            ReDim Preserve A(1 To 2, 1 To 1)
            RaiseEvent Out(CStr(A(1, 1)) & " " & CStr(A(2, 1)) & " " & CStr(UBound(A, 2)))
            On Error Resume Next
            ReDim Preserve A(1 To 3, 1 To 1)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A, 1))): Err.Clear
            ReDim Preserve A(0 To 2, 1 To 1)
            RaiseEvent Out(CStr(Err.number)): Err.Clear
            ReDim Preserve A(1 To 5)
            RaiseEvent Out(CStr(Err.number)): Err.Clear
            Dim B() As String
            ReDim Preserve B(2)
            B(2) = "x"
            RaiseEvent Out(B(2) & CStr(UBound(B)))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["11 12 13 0 21 22 23 0 ", "11 21 1", "9 2", "9", "9", "x2"])
    }

    @Test
    func erase_FixedResetsDynamicReleases() throws
    {
        let r = try Exec.evalMain(#"""
            Dim F(1 To 2) As String, D() As Long
            F(1) = "a"
            ReDim D(4)
            Erase F, D
            RaiseEvent Out("[" & F(1) & "]" & CStr(UBound(F)))
            On Error Resume Next
            RaiseEvent Out(CStr(UBound(D)))
            RaiseEvent Out(CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["[]2", "9"])
    }

    @Test
    func arrayAssignment_CopiesElements() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A() As Long, B() As Long, F(1 To 3) As Long
            F(1) = 1: F(3) = 3
            A = F
            F(1) = 100
            RaiseEvent Out(CStr(LBound(A)) & " " & CStr(UBound(A)) & " " & CStr(A(1)) & " " & CStr(A(3)))
            A = B
            On Error Resume Next
            RaiseEvent Out(CStr(UBound(A)))
            RaiseEvent Out(CStr(Err.number))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1 3 1 3", "9"])
    }

    @Test
    func arrayParameters_ByReference_FixedArrayParameterReDimIs10() throws
    {
        let r = try Exec.evalMain(#"""
            Dim D() As Long, F(2) As Long
            Fill D
            RaiseEvent Out(CStr(UBound(D)) & " " & CStr(D(1)))
            On Error Resume Next
            Fill F
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(F)))
            Err.Clear
            Clear F
            RaiseEvent Out(CStr(Err.number))
            """#, #"""
            Sub Fill(V() As Long)
                ReDim V(1 To 5)
                V(1) = 8
            End Sub
            Sub Clear(V() As Long)
                Erase V
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["5 8", "10 2", "10"])
    }

    @Test
    func locking_ModuleArray_Error10AndUnchanged() throws
    {
        let r = try Exec.evalMain(#"""
            ReDim A(1 To 3)
            A(2) = 5
            Hold A(2)
            ReDim A(1)
            RaiseEvent Out(CStr(UBound(A)))
            """#, #"""
            Dim A() As Long
            Sub Hold(E As Long)
                Dim B() As Long
                On Error Resume Next
                ReDim A(9)
                RaiseEvent Out(CStr(Err.number))
                Err.Clear
                Erase A
                RaiseEvent Out(CStr(Err.number))
                Err.Clear
                A = B
                RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A)) & " " & CStr(E))
            End Sub
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["10", "10", "10 3 5", "1"])
    }

    @Test
    func records_CopyByValue_NestedAndArraysOfRecords() throws
    {
        let r = try Exec.evalMain(#"""
            Dim P As Waypoint, Q As Waypoint
            Dim Trip As Route
            Dim Path(1 To 2) As Waypoint
            P.X = 1: P.Name = "p"
            Q = P
            Q.X = 2
            Path(1) = Q
            Path(1).Name = "first"
            Trip.Start = Path(1)
            Trip.Stops(2).Y = 9
            RaiseEvent Out(CStr(P.X) & P.Name & " " & CStr(Q.X) & Q.Name & " " & CStr(Path(1).X) & Path(1).Name & " " & Trip.Start.Name & CStr(Trip.Stops(2).Y))
            """#, Waypoint + #"""

            Type Route
                Start As Waypoint
                Stops(1 To 3) As Waypoint
            End Type
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["1p 2p 2first first9"])
    }

    @Test
    func storage_ExampleCellsAndFrames() throws
    {
        // §17.1 example: Dim path(1 To 20) As Waypoint occupies 20 × 3 = 60 cells
        let host = ExecTestHost()
        let instance = try Exec.instance(Waypoint + #"""

            Dim Path(1 To 20) As Waypoint
            Dim Names() As String
            Public Sub Main()
                ReDim Names(1 To 1000)
                Names(1) = "abc"
                Sleep 10
                Inner "xy"
                Erase Names
            End Sub
            Sub Inner(ByVal S As String)
                Dim L(1 To 5) As Long
                Sleep 10
            End Sub
            """#, host)
        #expect(instance.account.cells == 60)
        _ = instance.run("Main")
        try host.advance(instance, 0)
        #expect(instance.account.cells == 60 + 1000)
        #expect(instance.account.stringData == 3)
        try host.advance(instance, 10)
        // Inner's frame: S (1) + L (5); "xy" is string data
        #expect(instance.account.cells == 60 + 1000 + 6)
        #expect(instance.account.stringData == 5)
        try host.advance(instance, 20)
        #expect(instance.account.cells == 60)
        #expect(instance.account.stringData == 0)
        #expect(instance.isIdle)
    }

    @Test
    func storage_LimitError7_ChangesNothing() throws
    {
        let r = try Exec.evalMain(#"""
            Dim A() As Long
            ReDim A(1 To 10)
            On Error Resume Next
            ReDim A(1 To 100)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A))): Err.Clear
            Big
            RaiseEvent Out(CStr(Err.number)): Err.Clear
            ReDim A(1 To 40)
            RaiseEvent Out(CStr(Err.number) & " " & CStr(UBound(A))): Err.Clear
            """#, #"""
            Sub Big()
                Dim L(1 To 60) As Long
                RaiseEvent Out("never")
            End Sub
            """#, limits: Exec.limits { $0.maxStorageCells = 50 })
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["7 10", "7", "0 40"])
    }

    @Test
    func storage_StringData_Error7_CellKeepsOldValue() throws
    {
        let r = try Exec.evalMain(#"""
            Dim S As String, T As String
            S = String$(60, "a")
            On Error Resume Next
            T = String$(50, "b")
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Len(T))): Err.Clear
            S = "short"
            T = String$(50, "b")
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Len(T)))
            """#, limits: Exec.limits { $0.maxStringData = 100 })
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["7 0", "0 50"])
    }

    @Test
    func storage_ManyFramesAccounted_RecursionHitsError7() throws
    {
        // every frame allocates its locals: 30 frames × 10 cells exceed 200 cells
        let r = try Exec.evalMain(#"""
            On Error Resume Next
            Deep 1
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Deepest))
            """#, #"""
            Dim Deepest As Long
            Sub Deep(ByVal N As Long)
                Dim L(1 To 9) As Long
                Deepest = N
                Deep N + 1
            End Sub
            """#, limits: Exec.limits { $0.maxStorageCells = 200 })
        #expect(r.isCompleted, "\(r.summary)")
        // module: 1 cell; Main frame 0 cells; each Deep frame 1 + 9 = 10 cells: 19 frames fit (191 cells)
        #expect(r.out == ["7 19"])
    }

    @Test
    func createInstance_LoweredStorageLimit_IsLimitExceeded_EntryFrameError7() throws
    {
        let program = try Exec.program("Dim A(99) As Long\nPublic Sub Main()\nEnd Sub\n")
        let refused = try ScriptInstance.create(program, ExecTestHost(), seed: 0, limits: Exec.limits { $0.maxStorageCells = 99 })
        #expect(refused.instance == nil)
        #expect(refused.refusals == ["limit-exceeded"])
        #expect(try ScriptInstance.create(program, ExecTestHost(), seed: 0, limits: Exec.limits { $0.maxStorageCells = 100 }).instance != nil)
        let r = try Exec.eval("Public Sub Main()\n    Dim L(1 To 20) As Long\nEnd Sub\n", limits: Exec.limits { $0.maxStorageCells = 10 })
        #expect(r.status == "failed")
        #expect(r.error?.number == 7 && r.error?.statement == -1)
    }

    @Test
    func createInstance_RefusesNonExecutableProgram() throws
    {
        let parsed = CharacterScript.parse("Version 1.0\nPublic Sub Main()\n    X = 1\nEnd Sub\n")
        let program = CharacterScript.bind(parsed.tree!).program
        #expect(throws: ScriptEngineMisuse.self) { try ScriptInstance.create(program, ExecTestHost(), seed: 0) }
    }

    @Test
    func stringLength_LoweredLimitIsError14() throws
    {
        let r = try Exec.evalMain(#"""
            Dim S As String
            On Error Resume Next
            S = String$(10, "a") & "b"
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Len(S)))
            """#, limits: Exec.limits { $0.maxStringLength = 10 })
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["14 0"])
    }

    @Test
    func stringGrowth_HitsError14AtDefaultLimit() throws
    {
        let r = try Exec.evalMain(#"""
            Dim S As String
            S = "x"
            On Error GoTo Full
            Do
                S = S & S
            Loop
            Full:
            RaiseEvent Out(CStr(Err.number) & " " & CStr(Len(S)))
            """#)
        #expect(r.isCompleted, "\(r.summary)")
        #expect(r.out == ["14 65536"])
    }
}
