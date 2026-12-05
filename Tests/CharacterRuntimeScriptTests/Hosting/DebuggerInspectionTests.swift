// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): DebuggerInspectionTests.cs.

import Foundation
import Testing
@testable import CharacterRuntimeScript

/// The debugger and inspection contract of CharacterScript.md §16.6 on the public SDK: suspension reasons, pending pauses, execution
/// contexts and their frames, variable categories, array metadata and pages, and passive inspection changing nothing.
@Suite struct DebuggerInspectionTests {
    static let out = "Event Out(ByVal S As String)\n"

    static func id(_ instance: ScriptHostInstance, _ statement: String, sourceLocation: SourceLocation = #_sourceLocation) -> Int {
        let id = Exec.statementId(instance.engine.program, statement)
        #expect(id >= 0, "\(statement)", sourceLocation: sourceLocation)
        return id
    }

    // ───────────────────────────── suspension points and reasons ─────────────────────────────

    @Test func noBranchStartsWhileTheInstanceIsSuspended() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Parallel
                    Branch
                        RaiseEvent Out("b1")
                        Sleep 10
                        RaiseEvent Out("b1 late")
                    Branch
                        RaiseEvent Out("b2")
                    End Parallel
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"b1\")")])
            try rig.run(instance)
            try rig.advance(0)
            #expect(instance.isSuspended)
            #expect(rig.raised.isEmpty)
            // nothing runs while suspended: further advances start no branch
            #expect(try !rig.advance(50).reachedTarget)
            #expect(rig.raised.isEmpty)
            let contexts = try instance.executionContexts()
            #expect(contexts.map(\.state) == [.waiting, .suspended, .notStarted])
            #expect(contexts[0].wait == .branches)
            #expect(contexts[2].procedure == nil && contexts[2].statement == nil && contexts[2].callStack.isEmpty)
            try instance.setBreakpoints([])
            try instance.resume()
            try rig.advance(20)
            // the same order as without the suspension: b1 runs to its Sleep, then b2 starts
            #expect(rig.raised == ["Out b1 @0", "Out b2 @0", "Out b1 late @10"])
        }
    }

    @Test func nestedParallelStartsResumeInnermostFirst() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Parallel
                    Branch
                        Parallel
                        Branch
                            RaiseEvent Out("i1")
                            Sleep 5
                        Branch
                            RaiseEvent Out("i2")
                        End Parallel
                    Branch
                        RaiseEvent Out("o2")
                    End Parallel
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"i1\")")])
            try rig.run(instance)
            try rig.advance(0)
            #expect(rig.raised.isEmpty)
            let contexts = try instance.executionContexts()
            #expect(contexts.count == 5)
            #expect(contexts.map(\.state) == [.waiting, .waiting, .suspended, .notStarted, .notStarted])
            #expect(contexts.map(\.branch.count) == [0, 1, 2, 2, 1])
            #expect(contexts[2].parent == contexts[1].branch)
            #expect(contexts[4].parent == [])
            try instance.setBreakpoints([])
            try instance.resume()
            try rig.advance(10)
            #expect(rig.raised == ["Out i1 @0", "Out i2 @0", "Out o2 @0"])
        }
    }

    @Test func anExplicitPauseHasReasonPauseAndBreakpointsWinAtTheSameStatement() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    Sleep 10\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\nEnd Sub\n")
            try rig.run(instance)
            try rig.advance(5)
            #expect(instance.suspendReason == nil)
            try instance.suspend()
            #expect(instance.isSuspendPending)
            try rig.advance(100)
            #expect(instance.suspendReason == .pause)
            #expect(rig.of(.paused).map(\.reason) == ["pause"])
            #expect(rig.of(.paused)[0].branch == [])
            #expect(rig.host.processedTime == 10)
            #expect(!instance.isSuspendPending)
            // a breakpoint and a pending pause at the same statement: breakpoint, and the pause is satisfied
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"b\")")])
            try instance.resume()
            try instance.suspend()
            #expect(instance.isSuspendPending)
            try rig.advance(100)
            #expect(instance.suspendReason == .breakpoint)
            #expect(instance.suspendedStatement == Self.id(instance, "RaiseEvent Out(\"b\")"))
            #expect(!instance.isSuspendPending)
            try instance.resume()
            try rig.advance(100)
            #expect(rig.of(.paused).map(\.reason) == ["pause", "breakpoint"])
            #expect(rig.raised == ["Out a @10", "Out b @10"])
        }
    }

    @Test func aStepAndAPendingPauseAtTheSameStatementGiveStep() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\n    RaiseEvent Out(\"c\")\nEnd Sub\n")
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"a\")")])
            try rig.run(instance)
            try rig.advance(0)
            try instance.setBreakpoints([])
            try instance.stepOver()
            try instance.suspend()
            try rig.advance(0)
            #expect(instance.suspendReason == .step)
            #expect(instance.suspendedStatement == Self.id(instance, "RaiseEvent Out(\"b\")"))
            // the suspension satisfied the pause and ended the step: resuming runs to the end
            #expect(!instance.isSuspendPending)
            try instance.resume()
            #expect(try rig.advance(0).reachedTarget)
            #expect(rig.of(.paused).map(\.reason) == ["breakpoint", "step"])
            #expect(rig.raisedTexts == ["Out a", "Out b", "Out c"])
        }
    }

    @Test func repeatedSuspendRequestsAreOnePause() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    Sleep 10\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\nEnd Sub\n")
            try rig.run(instance)
            try rig.advance(5)
            try instance.suspend()
            try instance.suspend()
            try instance.suspend()
            try rig.advance(100)
            #expect(instance.suspendReason == .pause)
            try instance.resume()
            #expect(try rig.advance(100).reachedTarget)
            #expect(rig.of(.paused).count == 1)
            #expect(rig.raisedTexts == ["Out a", "Out b"])
        }
    }

    @Test func suspendWhileSuspendedDoesNothing() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\nEnd Sub\n")
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"a\")")])
            try rig.run(instance)
            try rig.advance(0)
            try instance.suspend()
            #expect(!instance.isSuspendPending)
            try instance.setBreakpoints([])
            try instance.resume()
            #expect(try rig.advance(0).reachedTarget)
            #expect(rig.raised == ["Out a @0", "Out b @0"])
            #expect(rig.of(.paused).count == 1)
        }
    }

    // ───────────────────────────── withdrawing a pending pause ─────────────────────────────

    @Test func cancelSuspendWithdrawsOnlyAPendingPause() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    Sleep 10\n    RaiseEvent Out(\"a\")\n    RaiseEvent Out(\"b\")\nEnd Sub\n")
            #expect(try !instance.cancelSuspend())                  // nothing pending
            try rig.run(instance)
            try rig.advance(5)
            try instance.suspend()
            let t = rig.host.processedTime
            #expect(try instance.cancelSuspend())
            #expect(!instance.isSuspendPending)
            #expect(rig.host.processedTime == t)                     // nothing ran, no time passed
            #expect(rig.raised.isEmpty)
            #expect(try !instance.cancelSuspend())
            // while suspended it never resumes
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"a\")")])
            try rig.advance(100)
            #expect(instance.isSuspended)
            #expect(try !instance.cancelSuspend())
            #expect(instance.isSuspended)
            #expect(try !rig.advance(100).reachedTarget)
            try instance.setBreakpoints([])
            try instance.resume()
            try rig.advance(100)
            #expect(rig.raised == ["Out a @10", "Out b @10"])
            #expect(rig.of(.paused).map(\.reason) == ["breakpoint"])
        }
    }

    @Test func cancelSuspendKeepsAnActiveStep() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + "Public Sub Main()\n    RaiseEvent Out(\"a\")\n    Sleep 10\n    RaiseEvent Out(\"b\")\nEnd Sub\n")
            try instance.setBreakpoints([Self.id(instance, "Sleep 10")])
            try rig.run(instance)
            try rig.advance(0)
            try instance.setBreakpoints([])
            try instance.stepOver()                                  // the step target is the next statement, after the Sleep
            try rig.advance(5)
            try instance.suspend()
            #expect(try instance.cancelSuspend())
            try rig.advance(100)
            #expect(instance.suspendReason == .step)
            #expect(instance.suspendedStatement == Self.id(instance, "RaiseEvent Out(\"b\")"))
            #expect(rig.host.processedTime == 10)
        }
    }

    @Test func aPendingPauseOutlivesCompletionAndCancellationButNotDisposal() throws {
        try withRig { rig in
            var bindings = ScriptBindings()
            bindings.bindCharacter("a", to: rig.agent())
            let instance = try rig.create("""
                Dim A As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    A.Play "Greet"
                End Sub
                Public Sub Waits()
                    Sleep 1000
                End Sub
                """, bindings)
            try rig.run(instance)
            try rig.advance(100)
            #expect(try instance.executionContexts().map(\.wait) == [.request])
            try instance.suspend()
            try rig.advance(1000)                                    // Main ends without another statement
            #expect(instance.isIdle)
            #expect(!instance.isSuspended)
            #expect(instance.isSuspendPending)
            #expect(try instance.executionContexts().isEmpty)        // a finished execution has no contexts
            let waits = try rig.run(instance, "Waits")
            // the pause takes effect at the first statement of the next execution
            try rig.advance(1000)
            #expect(instance.isSuspended)
            #expect(instance.suspendReason == .pause)
            #expect(rig.host.processedTime == 1000)
            #expect(try single(instance.executionContexts()).execution.entry == "Waits")
            try instance.resume()
            try rig.advance(1500)
            try instance.suspend()
            #expect(try waits.cancel())                              // cancelling the execution keeps the pause pending
            #expect(instance.isSuspendPending)
            try instance.dispose()
            #expect(!instance.isSuspendPending)
        }
    }

    @Test func endClearsAPendingPause() throws {
        try withRig { rig in
            let instance = try rig.create("Public Sub Main()\n    Sleep 10\n    End\nEnd Sub\n")
            try rig.run(instance)
            try rig.advance(5)
            // the pause takes effect before End; End then clears a pause requested afterwards
            try instance.suspend()
            try rig.advance(20)
            #expect(instance.suspendReason == .pause)
            try instance.resume()
            try rig.advance(20)
            #expect(instance.isEnded)
            try instance.suspend()
            #expect(!instance.isSuspendPending)
        }
    }

    // ───────────────────────────── branches and stepping in Parallel ─────────────────────────────

    @Test func steppingInsideABranchKeepsItsIdentityAndHoldsTheNextBranch() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Parallel
                    Branch
                        RaiseEvent Out("a1")
                        RaiseEvent Out("a2")
                    Branch
                        RaiseEvent Out("b1")
                    End Parallel
                    RaiseEvent Out("end")
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"a1\")")])
            try rig.run(instance)
            try rig.advance(0)
            let first = rig.of(.paused)[0]
            #expect(first.reason == "breakpoint")
            #expect(first.branch?.count == 1)
            try instance.setBreakpoints([])
            try instance.stepOver()
            try rig.advance(0)
            let second = rig.of(.paused)[1]
            #expect(second.reason == "step")
            #expect(second.branch == first.branch)
            #expect(second.statement == Self.id(instance, "RaiseEvent Out(\"a2\")"))
            #expect(rig.raisedTexts == ["Out a1"])                  // the second branch has not started
            #expect(try instance.executionContexts().map(\.state) == [.waiting, .suspended, .notStarted])
            // the branch finishes: the step continues in the enclosing context, over the Parallel
            try instance.stepOver()
            try rig.advance(0)
            let third = rig.of(.paused)[2]
            #expect(third.reason == "step")
            #expect(third.branch == [])
            #expect(third.statement == Self.id(instance, "RaiseEvent Out(\"end\")"))
            #expect(rig.raisedTexts == ["Out a1", "Out a2", "Out b1"])
            try instance.resume()
            try rig.advance(0)
            #expect(rig.raisedTexts == ["Out a1", "Out a2", "Out b1", "Out end"])
        }
    }

    @Test func scriptPausedIdentifiesTheSuspendedContext() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Parallel
                    Branch
                        Sleep 10
                    Branch
                        Sleep 20
                        RaiseEvent Out("x")
                    End Parallel
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"x\")")])
            try rig.run(instance)
            try rig.advance(100)
            let paused = try single(rig.of(.paused))
            let contexts = try instance.executionContexts()
            let suspended = try single(contexts.filter(\.isSuspension))
            #expect(suspended.matches(execution: paused.execution, branch: paused.branch))
            #expect(!contexts[0].matches(execution: paused.execution, branch: paused.branch))
            #expect(contexts[0].matches(execution: paused.execution, branch: nil))
            #expect(suspended.state == .suspended)
            #expect(suspended.wait == nil)
            #expect(suspended.parallel == ScriptParallelInfo(statement: Self.id(instance, "Parallel"), isAny: false, position: 2))
            #expect(suspended.statement == paused.statement)
            #expect(suspended.callStack == paused.callStack)
            // the finished first branch stays listed while its Parallel runs
            #expect(contexts[1].state == .completed)
            #expect(contexts[1].procedure == nil)
            // frames(execution) reads the suspended context
            #expect(try instance.frames(paused.execution!).map(\.statement) == [paused.statement!])
        }
    }

    @Test func aLosingParallelAnyBranchIsCancelledWhileItsParallelRuns() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Parallel Any
                    Branch
                        Sleep 10
                    Branch
                        Sleep 50
                    End Parallel
                    RaiseEvent Out("after")
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"after\")")])
            try rig.run(instance)
            try rig.advance(5)
            let waiting = try instance.executionContexts()
            #expect(waiting.map(\.state) == [.waiting, .waiting, .waiting])
            #expect(waiting.map(\.wait) == [.branches, .sleep, .sleep])
            #expect(waiting.map(\.wakeTimeMs) == [nil, 10, 50])
            #expect(waiting[1].parallel?.isAny == true)
            #expect(waiting.map(\.kind) == [.execution, .branch, .branch])
            try rig.advance(100)
            // the Parallel has finished: its branches are gone
            #expect(try instance.executionContexts().count == 1)
        }
    }

    // ───────────────────────────── contexts and frames ─────────────────────────────

    @Test func contextsAreSnapshotsAndFramesFollowTheLiveContext() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Dim Count As Long
                Public Sub Main()
                    Dim Mine As Long
                    Mine = 7
                    Parallel
                    Branch
                        Count = 1
                        Sleep 30
                    Branch
                        Sleep 10
                        Helper 3
                    End Parallel
                End Sub
                Sub Helper(ByVal N As Long)
                    Sleep 50
                End Sub
                """)
            try rig.run(instance)
            try rig.advance(20)
            #expect(!instance.isSuspended)
            let contexts = try instance.executionContexts()
            #expect(contexts.count == 3)
            let helper = contexts[2]
            #expect(helper.kind == .branch)
            #expect(helper.wait == .sleep)
            #expect(helper.wakeTimeMs == 60)
            #expect(helper.procedure == "Helper")
            #expect(helper.callStack.map(\.procedure) == ["Helper", "Main"])
            let frames = try instance.frames(helper)
            #expect(frames.map(\.procedure) == ["Helper", "Main"])
            let n = try single(frames[0].variables)
            #expect(n.category == .parameter)
            #expect(n.passing == .byVal)
            #expect(n.value == .long(3))
            #expect(try single(frames[1].variables.filter { $0.name == "Mine" }).value == .long(7))
            #expect(!helper.isSuspension)
            #expect(helper.matches(execution: helper.execution, branch: helper.branch))
            // a snapshot does not change; the finished context has no frames
            try rig.advance(100)
            #expect(helper.state == .waiting)
            #expect(try instance.frames(helper).isEmpty)
            #expect(try instance.executionContexts().isEmpty)
        }
    }

    @Test func handlerAndDoEventsContexts() throws {
        try withRig { rig in
            let agent = rig.agent()
            var bindings = ScriptBindings()
            bindings.bindCharacter("a", to: agent)
            let instance = try rig.create("""
                Dim WithEvents A As Character
                Public Sub Main()
                    Set A = HostCharacter("a")
                    Sleep 10
                    DoEvents
                    Sleep 100
                End Sub
                Sub A_Click()
                    Sleep 20
                End Sub
                """, bindings)
            let main = try rig.run(instance)
            let before = try instance.executionContexts()
            #expect(before.map(\.state) == [.notStarted])
            #expect(before[0].procedure == nil && before[0].callStack.isEmpty)
            try rig.advance(5)
            try instance.reportClick(agent)
            try rig.advance(15)
            let contexts = try instance.executionContexts()
            #expect(contexts.map(\.kind) == [.execution, .handler])
            #expect(contexts.map(\.wait) == [.handlers, .sleep])
            #expect(contexts[1].execution.isHandler)
            #expect(contexts[1].procedure == "A_Click")
            #expect(contexts[1].parent == nil && contexts[1].parallel == nil)
            #expect(contexts[0].execution === main)
            try rig.advance(40)
            #expect(try instance.executionContexts().map(\.wait) == [.sleep])
        }
    }

    @Test func inspectionRefusesForeignAndDisposedTargets() throws {
        try withRig { rig in
            let one = try rig.create("Public Sub Main()\n    Sleep 10\nEnd Sub\n")
            let two = try rig.create("Dim A() As Long\nPublic Sub Main()\n    Sleep 10\nEnd Sub\n")
            try rig.run(one)
            try rig.advance(0)
            let context = try single(one.executionContexts())
            #expect(misuseKind { _ = try two.frames(context) } == .invalidArgument)
            let array = try single(two.moduleVariables(includeElements: false))
            #expect(misuseKind { _ = try one.arrayElements(of: array, start: 0, count: 1) } == .invalidArgument)
            #expect(misuseKind { _ = try one.arrayInfo(of: array) } == .invalidArgument)
            #expect(misuseKind { _ = try two.arrayElements(of: array, start: -1, count: 1) } == .invalidArgument)
            #expect(misuseKind { _ = try two.arrayElements(of: array, start: 0, count: -1) } == .invalidArgument)
            let scalar = try single(one.frames(context)).variables
            #expect(scalar.isEmpty)
            let module = try two.moduleVariables(includeElements: false)
            #expect(misuseKind { _ = try two.arrayElements(of: ScriptDebugVariable(name: "X", type: "Long", value: .long(1), object: nil, children: nil, category: .local, passing: nil, isWithEvents: false, declaration: nil, objectKind: nil, agent: nil, array: nil, storage: nil, owner: two), start: 0, count: 1) } == .invalidArgument)
            #expect(try two.arrayElements(of: module[0], start: 0, count: 10).isEmpty)
            try one.dispose()
            #expect(misuseKind { _ = try one.executionContexts() } == .disposed)
            #expect(misuseKind { _ = try one.frames(context) } == .disposed)
            #expect(misuseKind { _ = try one.moduleVariables(includeElements: false) } == .disposed)
            #expect(misuseKind { _ = try one.cancelSuspend() } == .disposed)
            #expect(!one.isSuspendPending)
            #expect(one.suspendReason == nil)
        }
    }

    // ───────────────────────────── variables and arrays ─────────────────────────────

    @Test func largeArraysGiveMetadataWithoutElementsAndBoundedPages() throws {
        try withRig { rig in
            let instance = try rig.create("""
                Dim Big() As Double
                Dim Small(2 To 3, -1 To 0) As Long
                Public Sub Main()
                    ReDim Big(1 To 500000)
                    Big(250000) = 2.5
                    Small(3, 0) = 9
                    Sleep 10
                    ReDim Big(0 To 4)
                    Sleep 10
                End Sub
                """)
            try rig.run(instance)
            try rig.advance(0)
            let clock = ContinuousClock()
            let start = clock.now
            let variables = try instance.moduleVariables(includeElements: false)
            let elapsed = clock.now - start
            let big = variables[0]
            #expect(big.children == nil)
            #expect(big.category == .module)
            let info = try #require(big.array)
            #expect(info.elementType == "Double" && info.isAllocated && !info.isFixed && info.rank == 1)
            #expect(info.bounds == [ScriptArrayBound(lower: 1, upper: 500000)])
            #expect(info.count == 500000)
            #expect(elapsed < .milliseconds(200), "metadata took \(elapsed)")
            let page = try instance.arrayElements(of: big, start: 249999, count: 3)
            #expect(page.map(\.name) == ["(250000)", "(250001)", "(250002)"])
            #expect(page[0].value == .double(2.5))
            #expect(page[0].category == .element)
            #expect(page[0].declaration == nil)
            #expect(try instance.arrayElements(of: big, start: 0, count: Int.max).count == 10_000)
            #expect(try instance.arrayElements(of: big, start: 499_990, count: 1000).count == 10)
            #expect(try instance.arrayElements(of: big, start: 500000, count: 10).isEmpty)
            #expect(try instance.arrayElements(of: big, start: 3, count: 0).isEmpty)
            let small = variables[1]
            #expect(small.array?.bounds == [ScriptArrayBound(lower: 2, upper: 3), ScriptArrayBound(lower: -1, upper: 0)])
            #expect(small.array?.isFixed == true && small.array?.count == 4)
            let smallPage = try instance.arrayElements(of: small, start: 0, count: 10)
            #expect(smallPage.map(\.name) == ["(2, -1)", "(2, 0)", "(3, -1)", "(3, 0)"])
            #expect(smallPage[3].value == .long(9))
            // the legacy view keeps its first 1,000 elements and now also has the metadata
            let legacy = try instance.moduleVariables()[0]
            #expect(legacy.children?.count == 1000)
            #expect(legacy.array?.count == 500000)
            // the storage changes: the metadata of the variable is a snapshot, the pages and the current metadata follow the array
            try rig.advance(15)
            #expect(big.array?.count == 500000)
            #expect(try instance.arrayInfo(of: big).count == 5)
            #expect(try instance.arrayInfo(of: big).bounds == [ScriptArrayBound(lower: 0, upper: 4)])
            #expect(try instance.arrayElements(of: big, start: 0, count: 100).map(\.name) == ["(0)", "(1)", "(2)", "(3)", "(4)"])
        }
    }

    @Test func unallocatedArraysAndArraysInRecords() throws {
        try withRig { rig in
            let instance = try rig.create("""
                Type Shape
                    Name As String
                    Corners(1 To 3) As Long
                End Type
                Dim Pending() As String
                Dim Shapes(0 To 1) As Shape
                Dim One As Shape
                Public Sub Main()
                    Shapes(1).Corners(2) = 5
                    One.Name = "tri"
                    One.Corners(3) = 8
                    Sleep 10
                    ReDim Pending(1 To 2)
                    Sleep 10
                    Erase Pending
                    Sleep 10
                End Sub
                """)
            try rig.run(instance)
            try rig.advance(0)
            var module = try instance.moduleVariables(includeElements: false)
            let pending = module[0]
            #expect(pending.array == ScriptArrayInfo(elementType: "String", isAllocated: false, isFixed: false, rank: 0, bounds: nil, count: 0))
            #expect(try instance.arrayElements(of: pending, start: 0, count: 5).isEmpty)
            // a record: its fields, in declaration order; an array field gives its metadata only
            let one = module[2]
            #expect(one.type == "Shape")
            let fields = try #require(one.children)
            #expect(fields.map(\.name) == ["Name", "Corners"])
            #expect(fields.map(\.category) == [.field, .field])
            #expect(fields[0].value == .string("tri"))
            #expect(fields[0].declaration?.startLine == 3)
            #expect(fields[1].children == nil)
            #expect(fields[1].array?.count == 3 && fields[1].array?.isFixed == true)
            #expect(try instance.arrayElements(of: fields[1], start: 2, count: 1).map(\.value) == [.long(8)])
            // records inside array elements: fields with array metadata again
            let element = try single(instance.arrayElements(of: module[1], start: 1, count: 1))
            #expect(element.name == "(1)" && element.type == "Shape")
            let corners = try #require(element.children?[1])
            #expect(corners.array?.bounds == [ScriptArrayBound(lower: 1, upper: 3)])
            #expect(corners.children == nil)
            #expect(try instance.arrayElements(of: corners, start: 0, count: 3).map(\.value) == [.long(0), .long(5), .long(0)])
            // after ReDim and Erase the metadata follows the storage
            try rig.advance(15)
            #expect(try instance.arrayInfo(of: pending).bounds == [ScriptArrayBound(lower: 1, upper: 2)])
            module = try instance.moduleVariables(includeElements: false)
            #expect(module[0].array?.isAllocated == true && module[0].array?.rank == 1)
            try rig.advance(25)
            #expect(try instance.arrayInfo(of: pending).isAllocated == false)
            #expect(try instance.arrayElements(of: pending, start: 0, count: 5).isEmpty)
        }
    }

    @Test func variablesAreClassified() throws {
        try withRig { rig in
            let agent = rig.agent()
            var bindings = ScriptBindings()
            bindings.bindCharacter("a", to: agent)
            let instance = try rig.create(Self.out + """
                Dim WithEvents Owl As Character
                Dim Kept As Long
                Dim Values(1 To 3) As Long
                Public Sub Main()
                    Dim X As Long
                    X = 4
                    Set Owl = HostCharacter("a")
                    Kept = Twice(X, X, Values)
                End Sub
                Function Twice(ByVal V As Long, R As Long, Items() As Long) As Long
                    Static Seen As Long
                    Dim Tmp As Long
                    Seen = Seen + 1
                    Tmp = V * 2
                    RaiseEvent Out("here")
                    Twice = Tmp
                End Function
                """, bindings)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"here\")")])
            try rig.run(instance)
            try rig.advance(0)
            let context = try single(instance.executionContexts())
            let frame = try instance.frames(context)[0]
            #expect(frame.variables.map(\.name) == ["V", "R", "Items", "Twice", "Tmp", "Seen"])
            #expect(frame.variables.map(\.category) == [.parameter, .parameter, .parameter, .result, .local, .static])
            #expect(frame.variables.map(\.passing) == [.byVal, .byRef, .array, nil, nil, nil])
            #expect(frame.variables[1].value == .long(4))      // the ByRef parameter shows its target's value
            #expect(frame.variables[2].array?.isFixed == true) // the fixedness of the array it refers to
            #expect(frame.variables[2].children == nil)
            #expect(frame.variables[3].value == .long(0))
            #expect(frame.variables[4].value == .long(8))
            #expect(frame.variables[5].value == .long(1))
            #expect(frame.variables[4].declaration?.startLine == 14)   // after "Version 1.0" and the Event line
            #expect(frame.variables.allSatisfy { !$0.isWithEvents })
            let main = try instance.frames(context)[1]
            #expect(main.procedure == "Main")
            #expect(try single(main.variables).category == .local)
            let module = try instance.moduleVariables(includeElements: false)
            #expect(module[0].isWithEvents)
            #expect(module[0].objectKind == .character)
            #expect(module[0].agent === agent)
            #expect(module[0].object == "a")
            #expect(module[0].value == nil)
            #expect(module[1].category == .module)
            #expect(!module[1].isWithEvents)
            #expect(module[1].declaration?.startLine == 4 && module[1].declaration?.startColumn == 5)
            #expect(module.map(\.passing) == [nil, nil, nil])
            // the legacy views are the same variables with array elements
            let legacy = try instance.frames(context.execution)
            #expect(legacy[0].variables[2].children?.count == 3)
            #expect(legacy[0].variables[0] == frame.variables[0])
        }
    }

    @Test func recursionShowsEachInvocationAndSharedStatics() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Public Sub Main()
                    Dim R As Long
                    R = Down(3)
                End Sub
                Function Down(ByVal N As Long) As Long
                    Static Calls As Long
                    Calls = Calls + 1
                    If N > 1 Then
                        Down = Down(N - 1)
                    Else
                        RaiseEvent Out("bottom")
                    End If
                End Function
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"bottom\")")])
            try rig.run(instance)
            try rig.advance(0)
            let frames = try instance.frames(try single(instance.executionContexts()))
            #expect(frames.map(\.procedure) == ["Down", "Down", "Down", "Main"])
            #expect(frames.prefix(3).map { $0.variables[0].value } == [.long(1), .long(2), .long(3)])
            #expect(frames.prefix(3).map { $0.variables.last!.value } == [.long(3), .long(3), .long(3)])
            #expect(frames.prefix(3).map { $0.variables.last!.category } == [.static, .static, .static])
        }
    }

    // ───────────────────────────── the run is the same as without the debugger (review regressions) ─────────────────────────────

    /// Runs `source` to `targets` (each advance repeated until reached, as conformance does), with a breakpoint on `breakpoint` (cleared
    /// and resumed at the first suspension) or without; returns the raised events with their times and the script events other than
    /// `script-paused`.
    static func sameRun(_ source: String, breakpoint: String?, budget: Int? = nil, targets: [Double]) throws -> [String] {
        try withRig { rig in
            if let budget { try rig.host.setAdvanceBudget(budget) }
            let instance = try rig.create(source)
            if let breakpoint { try instance.setBreakpoints([id(instance, breakpoint)]) }
            try rig.run(instance)
            var resumed = false
            for t in targets {
                while true {
                    let result = try rig.advance(t)
                    if instance.isSuspended {
                        #expect(!resumed, "suspended twice")
                        resumed = true
                        try instance.setBreakpoints([])
                        try instance.resume()
                        continue
                    }
                    if result.reachedTarget { break }
                }
            }
            if breakpoint != nil { #expect(resumed, "the breakpoint was never reached") }
            let script = rig.events.filter { $0.type != .paused }.map { "\(ms($0.timeMs)) \($0.type.rawValue) \($0.statement.map(String.init) ?? "-")" }
            return rig.raised + script
        }
    }

    @Test func aSuspendedBranchContinuesBeforeEarlierContextsOfTheRound() throws {
        // review probe A: b0 is runnable again (Sleep 0) when b1 suspends; without the debugger b1 and b2 run before b0 continues
        let source = Self.out + """
            Public Sub Main()
                Parallel
                Branch
                    Sleep 0
                    RaiseEvent Out("b0 late")
                Branch
                    RaiseEvent Out("b1")
                Branch
                    RaiseEvent Out("b2")
                End Parallel
            End Sub
            """
        let plain = try Self.sameRun(source, breakpoint: nil, targets: [0, 10])
        #expect(plain.prefix(3) == ["Out b1 @0", "Out b2 @0", "Out b0 late @0"])
        #expect(try Self.sameRun(source, breakpoint: "RaiseEvent Out(\"b1\")", targets: [0, 10]) == plain)
    }

    @Test func theInterruptedRoundContinuesAfterTheSuspendedContext() throws {
        // review probe B: the breakpoint is in the second context of a round; the rest of that round runs before the next round
        let source = Self.out + """
            Public Sub Main()
                Parallel
                Branch
                    Sleep 0
                    RaiseEvent Out("a1")
                    Sleep 0
                    RaiseEvent Out("a2")
                Branch
                    Sleep 0
                    RaiseEvent Out("b1")
                    RaiseEvent Out("b2")
                End Parallel
            End Sub
            """
        let plain = try Self.sameRun(source, breakpoint: nil, targets: [0, 10])
        #expect(plain.prefix(4) == ["Out a1 @0", "Out b1 @0", "Out b2 @0", "Out a2 @0"])
        #expect(try Self.sameRun(source, breakpoint: "RaiseEvent Out(\"b2\")", targets: [0, 10]) == plain)
        #expect(try Self.sameRun(source, breakpoint: "RaiseEvent Out(\"b1\")", targets: [0, 10]) == plain)
        #expect(try Self.sameRun(source, breakpoint: "RaiseEvent Out(\"a2\")", targets: [0, 10]) == plain)
    }

    static let heldUnderBudget = out + """
        Public Sub Main()
            Dim i As Long
            Parallel
            Branch
                RaiseEvent Out("b1")
                For i = 1 To 3
                Next
                Sleep 10
                RaiseEvent Out("b1 late")
            Branch
                RaiseEvent Out("b2")
                Sleep 5
                RaiseEvent Out("b2 late")
            End Parallel
            RaiseEvent Out("end")
        End Sub
        """

    @Test func aHeldParallelStartUnderAnyAdvanceBudgetRunsAsWithoutTheBreakpoint() throws {
        // review probe 4: the budget runs out while (or right after) the held branch continues
        let targets: [Double] = [0, 3, 7, 12, 20, 30]
        for budget in [1, 2, 3, 4, 5, 6, 7, 8, 10, 13, 20, 40, 80, 1_000_000] {
            let plain = try Self.sameRun(Self.heldUnderBudget, breakpoint: nil, budget: budget, targets: targets)
            #expect(plain.prefix(5) == ["Out b1 @0", "Out b2 @0", "Out b2 late @5", "Out b1 late @10", "Out end @10"], "budget \(budget)")
            for breakpoint in ["RaiseEvent Out(\"b1\")", "RaiseEvent Out(\"b2\")", "For i = 1 To 3", "Sleep 10"] {
                let debugged = try Self.sameRun(Self.heldUnderBudget, breakpoint: breakpoint, budget: budget, targets: targets)
                #expect(debugged == plain, "budget \(budget), breakpoint \(breakpoint)")
            }
        }
    }

    @Test func aHeldParallelStoppedByTheBudgetReportsTheBudgetStop() throws {
        let source = Self.out + """
            Public Sub Main()
                Dim i As Long
                Parallel
                Branch
                    RaiseEvent Out("b1")
                    For i = 1 To 100000
                    Next
                Branch
                    RaiseEvent Out("b2")
                End Parallel
            End Sub
            """
        var states = [[String]]()
        for bp in [false, true] {
            try withRig { rig in
                try rig.host.setAdvanceBudget(1000)
                let instance = try rig.create(source)
                if bp { try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"b1\")")]) }
                try rig.run(instance)
                try rig.advance(0)
                if bp { #expect(instance.isSuspended); try instance.setBreakpoints([]); try instance.resume(); try rig.advance(0) }
                states.append(try instance.executionContexts().map { "\($0.state.rawValue)/\($0.wait?.rawValue ?? "-")" } + rig.raisedTexts)
            }
        }
        #expect(states[0] == ["runnable/budget", "runnable/budget", "not-started/-", "Out b1"])
        #expect(states[1] == states[0])
    }

    // ───────────────────────────── stale storage and the compatibility views (review regressions) ─────────────────────────────

    @Test func arraysThatAreNoLongerStorageAreRefused() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Type R
                    X(1 To 3) As Long
                End Type
                Dim G As R
                Dim Rs() As R
                Private Sub P()
                    Dim L(1 To 3) As Long
                    Dim D() As Long
                    Dim Q As R
                    L(1) = 7
                    ReDim D(0 To 1)
                    RaiseEvent Out("in")
                End Sub
                Public Sub Main()
                    G.X(1) = 1
                    ReDim Rs(1 To 3)
                    P
                    RaiseEvent Out("mid")
                    ReDim Preserve Rs(1 To 2)
                    RaiseEvent Out("shrunk")
                    Erase Rs
                    RaiseEvent Out("end")
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"in\")")])
            try rig.run(instance)
            try rig.advance(0)
            let local = try instance.frames(try single(instance.executionContexts()))[0].variables
            let l = local[0], d = local[1], qx = try #require(local[2].children?[0])
            #expect(try instance.arrayElements(of: l, start: 0, count: 1).map(\.value) == [.long(7)])
            #expect(try instance.arrayInfo(of: d).count == 2)
            #expect(try instance.arrayInfo(of: qx).count == 3)
            let module = try instance.moduleVariables(includeElements: false)
            let gx = try #require(module[0].children?[0])
            let rs = module[1]
            let elementArrays = try instance.arrayElements(of: rs, start: 0, count: 3).map { $0.children![0] }
            // the frame returns: its arrays (and the arrays in its records) are no longer storage
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"mid\")"), Self.id(instance, "RaiseEvent Out(\"shrunk\")"),
                                         Self.id(instance, "RaiseEvent Out(\"end\")")])
            try instance.resume()
            try rig.advance(0)
            for stale in [l, d, qx] {
                #expect(misuseKind { _ = try instance.arrayElements(of: stale, start: 0, count: 1) } == .invalidArgument)
                #expect(misuseKind { _ = try instance.arrayInfo(of: stale) } == .invalidArgument)
            }
            #expect(try instance.arrayInfo(of: gx).count == 3)
            // ReDim Preserve keeps the arrays of the kept elements and discards those of the dropped one
            try instance.resume()
            try rig.advance(0)
            #expect(try instance.arrayInfo(of: elementArrays[0]).count == 3)
            #expect(try instance.arrayInfo(of: elementArrays[1]).count == 3)
            #expect(misuseKind { _ = try instance.arrayInfo(of: elementArrays[2]) } == .invalidArgument)
            #expect(try instance.arrayInfo(of: rs).count == 2)
            // Erase of a dynamic array discards its elements; the array variable itself stays storage
            try instance.resume()
            try rig.advance(0)
            #expect(misuseKind { _ = try instance.arrayInfo(of: elementArrays[0]) } == .invalidArgument)
            #expect(try instance.arrayInfo(of: rs).isAllocated == false)
            #expect(try instance.arrayElements(of: rs, start: 0, count: 1).isEmpty)
            try instance.resume()
            try rig.advance(0)
        }
    }

    @Test func compatibilityViewsListElementsOfTopLevelArraysOnly() throws {
        try withRig { rig in
            let instance = try rig.create(Self.out + """
                Type R
                    X(1 To 500) As Long
                End Type
                Dim Rs(1 To 1200) As R
                Dim One As R
                Public Sub Main()
                    Dim Mine(1 To 3) As R
                    RaiseEvent Out("here")
                End Sub
                """)
            try instance.setBreakpoints([Self.id(instance, "RaiseEvent Out(\"here\")")])
            let execution = try rig.run(instance)
            try rig.advance(0)
            let module = try instance.moduleVariables()
            let rs = module[0]
            #expect(rs.children?.count == 1000)
            let field = try #require(rs.children?[0].children?[0])
            #expect(field.children == nil)
            #expect(field.array?.count == 500)
            #expect(module[1].children?[0].children == nil)               // a record field array: metadata only
            #expect(module[1].children?[0].array?.count == 500)
            let local = try single(try instance.frames(execution)[0].variables)
            #expect(local.children?.count == 3)
            #expect(local.children?[0].children?[0].children == nil)
            #expect(try instance.arrayElements(of: field, start: 499, count: 5).map(\.name) == ["(500)"])
        }
    }

    // ───────────────────────────── non-interference ─────────────────────────────

    static let busy = """
        Dim A As Character
        Dim B As Character
        Dim Values(1 To 50) As Single
        Event Out(ByVal S As String)
        Public Sub Main()
            Dim I As Long
            Set A = HostCharacter("a")
            Set B = HostCharacter("b")
            For I = 1 To 50
                Values(I) = Rnd
            Next
            Parallel
            Branch
                A.Play "Greet"
                RaiseEvent Out(CStr(Rnd))
            Branch
                Sleep 70
                B.Play "Wave"
                RaiseEvent Out(CStr(Values(7)))
            Branch
                Sleep 0
                RaiseEvent Out(CStr(Int(Rnd * 1000)))
            End Parallel
            A.Play "Wave"
            RaiseEvent Out("end " & CStr(Rnd))
        End Sub
        """

    static func trace(inspect: Bool) throws -> [String] {
        try withRig { rig in
            var bindings = ScriptBindings()
            bindings.bindCharacter("a", to: rig.agent("a"))
            bindings.bindCharacter("b", to: rig.agent("b"))
            let instance = try rig.create(busy, bindings, options: ScriptInstanceOptions(seed: 42))
            var trace = [String]()
            func look() throws {
                if !inspect || instance.isDisposed { return }
                for c in try instance.executionContexts() {
                    for f in try instance.frames(c) {
                        for v in f.variables where v.array != nil { _ = try instance.arrayElements(of: v, start: 0, count: 100) }
                    }
                    _ = try instance.frames(c.execution)
                }
                for v in try instance.moduleVariables(includeElements: false) where v.array != nil {
                    _ = try instance.arrayElements(of: v, start: 0, count: 100)
                    _ = try instance.arrayInfo(of: v)
                }
                _ = try instance.moduleVariables()
                _ = instance.isSuspendPending
                _ = instance.suspendReason
            }
            let raised = instance.onEventRaised
            instance.onScriptEvent = { _ in try look() }
            instance.onEventRaised = { e in try raised?(e); try look() }
            try rig.run(instance)
            var t = 0.0
            while t <= 1200 {
                let result = try rig.advance(t)
                for item in result.trace {
                    switch item {
                    case .script(let s):
                        trace.append("\(s.timeMs) \(s.type.rawValue) \(s.statement.map(String.init) ?? "-") \(s.request.map { String($0.id) } ?? "-")")
                    case .runtime(let r):
                        let name = rig.agents.agents.first { $0.id == r.agentId }?.name ?? "?"
                        trace.append("\(name) \(r.timeMs) \(r.kind)")
                    }
                }
                try look()
                t += 16
            }
            trace += rig.raised
            return trace
        }
    }

    @Test func passiveInspectionChangesNothing() throws {
        let plain = try Self.trace(inspect: false)
        let inspected = try Self.trace(inspect: true)
        #expect(plain.count > 20)
        #expect(plain == inspected)
    }
}
