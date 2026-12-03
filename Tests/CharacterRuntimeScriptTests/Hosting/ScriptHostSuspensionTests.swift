// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation
import Testing
@testable import CharacterRuntimeScript

private let out = "Event Out(ByVal S As String)\n"

private func statement(_ instance: ScriptHostInstance, _ text: String) -> Int {
    let id = Exec.statementId(instance.engine.program, text)
    #expect(id >= 0, "\(text)")
    return id
}

/// `reachedTarget` while the debugger suspends execution (CharacterScript.md §9.3 *Paused execution*): an advance in which an instance
/// is, or becomes, suspended returns with T where the instance was suspended and `reachedTarget` false — also when that T equals the
/// target — and no advance moves T while the instance stays suspended. Logical time is never changed to report the target.
@Suite struct ScriptHostSuspensionTests {
    private func frozen(_ rig: Rig, _ target: Double, _ t: Double, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let steps = rig.steps.count
        let result = try rig.advance(target)
        #expect(!result.reachedTarget, sourceLocation: sourceLocation)
        #expect(result.trace.isEmpty, sourceLocation: sourceLocation)
        #expect(rig.host.processedTime == t && rig.clock.nowMs == t, sourceLocation: sourceLocation)
        #expect(rig.steps.count == steps, sourceLocation: sourceLocation)      // no agent of the script host advanced
    }

    @Test func aBreakpointBeforeTheTargetStopsTheAdvanceThere() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + "Public Sub Main()\n    Sleep 50\n    RaiseEvent Out(\"x\")\n    Sleep 100\n    RaiseEvent Out(\"y\")\nEnd Sub\n")
            try instance.setBreakpoints([statement(instance, "RaiseEvent Out(\"x\")")])
            let execution = try rig.run(instance)
            #expect(try !rig.advance(100).reachedTarget)
            #expect(instance.isSuspended && rig.host.isSuspended)
            #expect(rig.host.processedTime == 50)
            try frozen(rig, 100, 50)                    // repeated advances while suspended
            try frozen(rig, 50, 50)                     // even with target = T
            try frozen(rig, 400, 50)
            try instance.setBreakpoints([])
            try instance.resume()
            #expect(try rig.advance(100).reachedTarget) // resuming continues from T
            #expect(rig.raised == ["Out x @50"])
            #expect(try rig.advance(150).reachedTarget)
            #expect(rig.raised == ["Out x @50", "Out y @150"])
            #expect(execution.state == .completed)
        }
    }

    @Test func aBreakpointExactlyAtTheTargetTimeIsNotReachingTheTarget() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + "Public Sub Main()\n    Sleep 100\n    RaiseEvent Out(\"x\")\nEnd Sub\n")
            try instance.setBreakpoints([statement(instance, "RaiseEvent")])
            try rig.run(instance)
            let result = try rig.advance(100)
            #expect(instance.isSuspended)
            #expect(rig.host.processedTime == 100)
            #expect(!result.reachedTarget)              // §9.3 Paused execution: false although T = target
            try frozen(rig, 100, 100)
            try instance.resume()
            #expect(try rig.advance(100).reachedTarget)
            #expect(rig.raised == ["Out x @100"])
        }
    }

    @Test func aSuspensionAtTheFirstSettleOfAnAdvanceAtTIsNotReachingTheTarget() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"x\")\nEnd Sub\n")
            try instance.suspend()
            try rig.run(instance)
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.isSuspended)
            try frozen(rig, 0, 0)
            try instance.resume()
            #expect(try rig.advance(0).reachedTarget)
            #expect(rig.raised == ["Out x @0"])
        }
    }

    @Test func everyCompletedStepSuspendsAgainAndReportsTheTargetNotReached() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + """
                Public Sub Main()
                    Dim X As Long
                    X = 1
                    Helper X
                    RaiseEvent Out(CStr(X))
                    Sleep 10
                    RaiseEvent Out("late")
                End Sub
                Sub Helper(V As Long)
                    V = V * 2
                    V = V + 1
                End Sub
                """)
            try instance.setBreakpoints([statement(instance, "Helper X")])
            let execution = try rig.run(instance)
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.suspendedStatement == statement(instance, "Helper X"))
            try instance.stepInto()
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.suspendedStatement == statement(instance, "V = V * 2"))
            try instance.stepOver()
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.suspendedStatement == statement(instance, "V = V + 1"))
            try instance.stepOut()
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.suspendedStatement == statement(instance, "RaiseEvent Out(CStr(X))"))
            try instance.stepOver()
            #expect(try !rig.advance(0).reachedTarget)
            #expect(instance.suspendedStatement == statement(instance, "Sleep 10"))
            #expect(rig.raised == ["Out 3 @0"])
            // stepping over a blocking point: the execution waits (not suspended) and pauses after it, at its logical time
            try instance.stepOver()
            #expect(try rig.advance(5).reachedTarget)
            #expect(!instance.isSuspended)
            #expect(try !rig.advance(20).reachedTarget)
            #expect(rig.host.processedTime == 10)
            #expect(instance.suspendedStatement == statement(instance, "RaiseEvent Out(\"late\")"))
            try instance.resume()
            #expect(try rig.advance(20).reachedTarget)
            #expect(rig.raised == ["Out 3 @0", "Out late @10"])
            #expect(execution.state == .completed)
        }
    }

    @Test func oneSuspendedInstanceFreezesEveryInstanceOfTheScriptHost() throws {
        try withRig { (rig: Rig) throws in
            let one = try rig.create(out + "Public Sub Main()\n    Sleep 40\n    RaiseEvent Out(\"one\")\nEnd Sub\n")
            let two = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"two\")\n    Sleep 30\n    RaiseEvent Out(\"two late\")\nEnd Sub\n")
            try one.setBreakpoints([statement(one, "RaiseEvent")])
            try rig.run(one); try rig.run(two)
            #expect(try !rig.advance(40).reachedTarget)  // suspended at the target time; two ran at 30 as usual
            #expect(rig.host.processedTime == 40)
            #expect(rig.raised == ["Out two @0", "Out two late @30"])
            #expect(rig.host.isSuspended && !two.isSuspended)
            try frozen(rig, 40, 40)
            try one.resume()
            #expect(try rig.advance(40).reachedTarget)
            #expect(rig.raised == ["Out two @0", "Out two late @30", "Out one @40"])

            // the other instance suspended in the same settle: that settle finishes for the first one (it runs as usual)
            let three = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"three\")\nEnd Sub\n")
            let four = try rig.create(out + "Public Sub Main()\n    RaiseEvent Out(\"four\")\nEnd Sub\n")
            try four.suspend()
            try rig.run(three); try rig.run(four)
            #expect(try !rig.advance(60).reachedTarget)
            #expect(rig.host.processedTime == 40)
            #expect(rig.raised.last == "Out three @40")
            try four.resume()
            #expect(try rig.advance(60).reachedTarget)
            #expect(rig.raised.last == "Out four @40")
        }
    }

    @Test func aBreakpointInAParallelBranchSuspendsTheInstance() throws {
        try withRig { (rig: Rig) throws in
            let instance = try rig.create(out + """
                Public Sub Main()
                    Parallel
                    Branch
                        Sleep 20
                        RaiseEvent Out("b1")
                    Branch
                        Sleep 40
                        RaiseEvent Out("b2")
                    End Parallel
                    RaiseEvent Out("end")
                End Sub
                """)
            try instance.setBreakpoints([statement(instance, "RaiseEvent Out(\"b1\")")])
            let execution = try rig.run(instance)
            #expect(try !rig.advance(20).reachedTarget)
            #expect(rig.host.processedTime == 20)
            #expect(instance.isSuspended)
            try frozen(rig, 100, 20)
            try instance.setBreakpoints([])
            try instance.resume()
            #expect(try rig.advance(100).reachedTarget)
            #expect(rig.raised == ["Out b1 @20", "Out b2 @40", "Out end @40"])
            #expect(execution.state == .completed)
        }
    }
}
