// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Testing
@testable import CharacterRuntimeBasic

/// No reference cycles: after run, settle and dispose, the instance, its program and syntax tree, its executions and their fibers
/// (Parallel branches, handler executions) are released once the host lets go of them.
@Suite struct ExecReleaseTests {
    /// Weak observers of everything a run creates.
    final class Watch {
        weak var instance: ScriptInstance?
        weak var program: BoundProgram?
        weak var tree: ScriptSyntaxTree?
        weak var host: ExecTestHost?
        var executions: [Weak<ScriptExecution>] = []
        var fibers: [Weak<ScriptFiber>] = []

        func see(_ instance: ScriptInstance) {
            self.instance = instance
            program = instance.program
            tree = instance.program.tree
            for e in instance.executions { see(e) }
            for b in instance.branches() { fibers.append(Weak(b.execution.root)); see(b.execution) }
            var stack = instance.executions.map { $0.root! }
            while let f = stack.popLast() {
                fibers.append(Weak(f))
                stack.append(contentsOf: f.children ?? [])
            }
        }

        func see(_ e: ScriptExecution) { executions.append(Weak(e)) }

        func expectReleased(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(instance == nil, "instance", sourceLocation: sourceLocation)
            #expect(program == nil, "program", sourceLocation: sourceLocation)
            #expect(tree == nil, "syntax tree", sourceLocation: sourceLocation)
            #expect(host == nil, "host", sourceLocation: sourceLocation)
            #expect(executions.allSatisfy { $0.value == nil }, "executions", sourceLocation: sourceLocation)
            #expect(fibers.allSatisfy { $0.value == nil }, "fibers", sourceLocation: sourceLocation)
        }
    }

    final class Weak<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    static let parallel = Exec.outEvent + """
        Public Sub Main()
            Parallel
            Branch
                Sleep 10
                RaiseEvent Out("a")
            Branch
                Parallel Any
                Branch
                    Sleep 5
                Branch
                    Sleep 50
                End Parallel
            End Parallel
        End Sub
        """

    @Test
    func emptyMain_RunSettleDispose_ReleasesEverything() throws {
        let watch = Watch()
        try {
            let host = ExecTestHost()
            watch.host = host
            let (instance, execution) = try Exec.start("Public Sub Main()\nEnd Sub\n", host)
            watch.see(instance)
            watch.see(execution)
            watch.fibers.append(Weak(execution.root))
            #expect(execution.status == .completed)
            try instance.dispose()
        }()
        watch.expectReleased()
    }

    @Test
    func parallel_Completed_ReleasesEverything() throws {
        let watch = Watch()
        try {
            let host = ExecTestHost()
            watch.host = host
            let (instance, execution) = try Exec.start(Self.parallel, host)
            watch.see(instance)   // while the branches run
            watch.see(execution)
            try host.advance(instance, 100)
            #expect(execution.status == .completed)
            #expect(host.out == ["Out a"])
            try instance.dispose()
        }()
        watch.expectReleased()
    }

    @Test
    func parallel_DisposedWhileBranchesWait_ReleasesEverything() throws {
        let watch = Watch()
        try {
            let host = ExecTestHost()
            watch.host = host
            let (instance, execution) = try Exec.start(Self.parallel, host)
            watch.see(instance)
            try host.advance(instance, 7)
            try instance.dispose()
            #expect(execution.status == .cancelled)
        }()
        watch.expectReleased()
    }

    @Test
    func handlerRuns_AndPendingRequest_ReleasesEverything() throws {
        let watch = Watch()
        try {
            let host = ExecTestHost()
            watch.host = host
            let (instance, _) = try Exec.start(Exec.outEvent + """
                Dim WithEvents Owl As Character
                Public Sub Main()
                    Set Owl = LoadCharacter("owl")
                End Sub
                Private Sub Owl_Click()
                    RaiseEvent Out("click")
                    Owl.Play "Wave"
                End Sub
                """, host)
            watch.see(instance)
            try instance.deliverEvent(host.character("owl"), "Click", [])
            try host.advance(instance, 0)
            watch.see(instance)   // the handler execution, waiting for its request
            #expect(host.out == ["Out click"])
            #expect(host.pending.count == 1)
            try instance.dispose()
        }()
        watch.expectReleased()
    }
}
