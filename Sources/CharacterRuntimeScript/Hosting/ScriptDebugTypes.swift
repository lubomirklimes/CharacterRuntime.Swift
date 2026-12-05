// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): ScriptDebugTypes.cs.

// Public debugger and inspection types (CharacterScript.md §16.6). Every value here is an immutable copy taken at the moment of the call:
// nothing gives access to interpreter storage, and nothing changes when the instance runs again.

/// Why the debugger suspended an instance (§16.6 *Reasons*; `script-paused` carries the raw value as its `reason`). When several hold at
/// one statement the first of `breakpoint`, `step`, `pause` applies.
public enum ScriptSuspendReason: String, Sendable, Hashable {
    case breakpoint, step, pause
}

/// The kind of an execution context (§16.6): the implicit branch of an entry, of a handler, or a `Branch` of a `Parallel`.
public enum ScriptContextKind: String, Sendable, Hashable {
    case execution, handler, branch
}

/// The state of an execution context (§16.6).
public enum ScriptContextState: String, Sendable, Hashable {
    /// Created, not yet run (an execution before its first settle; a branch its `Parallel` has not started yet).
    case notStarted = "not-started"
    /// Executing a statement (visible only from a host callback during an advance).
    case running
    /// At a blocking point whose condition is satisfied, or stopped by the advance budget: continues in the next settle.
    case runnable
    /// At a blocking point whose condition is not satisfied.
    case waiting
    /// The context the debugger suspended.
    case suspended
    /// A branch that finished normally while its `Parallel` still runs.
    case completed
    /// A branch that failed while its `Parallel` still runs.
    case failed
    /// A branch that was cancelled (for example a losing `Parallel Any` branch) while its `Parallel` still runs.
    case cancelled
}

/// The blocking point of a waiting or runnable context (§16.6 `wait`); a context without one has `wait == nil`.
public enum ScriptContextWait: String, Sendable, Hashable {
    case request
    case hostCall = "host-call"
    case sleep, event, branches, handlers, budget
}

/// The `Parallel` of a branch context: its statement id, whether it is `Parallel Any`, and the branch's position (1 for the first
/// `Branch`).
public struct ScriptParallelInfo: Sendable, Hashable {
    public let statement: Int
    public let isAny: Bool
    public let position: Int
}

/// An execution context (§16.6): one cooperative thread of an execution — its implicit branch, or one `Branch` of a running `Parallel` —
/// identified by the execution and the branch path (the statement ids of the enclosing `Branch` clauses, outermost first; empty for the
/// implicit branch), the same `branch` as `script-paused`, `script-error` and `script-statement` carry. A snapshot from
/// `ScriptHostInstance.executionContexts()`: its state members are copies taken at that moment and never change; `instance` and
/// `execution` are live handles (the instance weakly). Pass it to `ScriptHostInstance.frames(_:)` to read the live context's frames.
public final class ScriptExecutionContext: @unchecked Sendable, CustomStringConvertible {
    // @unchecked: the members are immutable; `fiber` (the engine's context, kept for `frames(_:)`) and the instance are only used by the
    // instance on the script host's thread. `execution` is the instance's execution handle (shared, as in script events).
    let fiber: ScriptFiber
    private weak var instanceRef: ScriptHostInstance?
    /// The instance (nil once it was released), held weakly as by `ScriptHostExecution`.
    public var instance: ScriptHostInstance? { instanceRef }
    public let execution: ScriptHostExecution
    /// The branch path (empty for the implicit branch of the execution).
    public let branch: [Int]
    public let kind: ScriptContextKind
    /// For a branch, the branch path of the context that runs its `Parallel`; nil for an implicit branch.
    public let parent: [Int]?
    /// For a branch, its `Parallel`; nil otherwise.
    public let parallel: ScriptParallelInfo?
    public let state: ScriptContextState
    /// The blocking point of a `waiting` or `runnable` context; nil otherwise.
    public let wait: ScriptContextWait?
    /// For `wait == .sleep`, the logical time (ms) the `Sleep` ends; nil otherwise.
    public let wakeTimeMs: Double?
    /// The procedure of the innermost frame (declared spelling), or nil when the context has no frame.
    public let procedure: String?
    /// The current statement of the innermost frame, or nil when the context has no frame.
    public let statement: Int?
    /// The instance is suspended in this context.
    public let isSuspension: Bool
    /// The call stack, innermost first, through the frames of the enclosing contexts (as `script-error`'s).
    public let callStack: [ScriptCallFrame]

    init(_ instance: ScriptHostInstance, _ view: ScriptContextView) {
        let f = view.fiber
        fiber = f
        instanceRef = instance
        execution = instance.wrap(f.execution)
        branch = f.branchPath
        kind = f.parent != nil ? .branch : f.execution.isHandler ? .handler : .execution
        parent = f.parent?.branchPath
        parallel = f.parallelOf.map { ScriptParallelInfo(statement: $0.statement, isAny: $0.isAny, position: f.index + 1) }
        state = switch view.state {
        case .notStarted: .notStarted
        case .running: .running
        case .runnable: .runnable
        case .waiting: .waiting
        case .suspended: .suspended
        case .completed: .completed
        case .failed: .failed
        case .cancelled: .cancelled
        }
        wait = switch view.wait {
        case .none: nil
        case .request: .request
        case .hostCall: .hostCall
        case .sleep: .sleep
        case .event: .event
        case .branches: .branches
        case .handlers: .handlers
        case .budget: .budget
        }
        wakeTimeMs = view.until
        procedure = view.procedure
        statement = view.statement
        isSuspension = view.isSuspension
        callStack = view.callStack.map(ScriptHostExecution.frame)
    }

    /// True when `execution` and `branch` identify this context (for example the `execution` and `branch` of `script-paused`); a nil
    /// branch is the implicit branch.
    public func matches(execution: ScriptHostExecution?, branch: [Int]?) -> Bool {
        execution === self.execution && (branch ?? []) == self.branch
    }

    public var description: String { "execution \(execution.id) [\(branch.map(String.init).joined(separator: ", "))] \(state.rawValue)" }
}

/// The declaration category of a debugger variable (§16.6).
public enum ScriptVariableCategory: String, Sendable, Hashable {
    case parameter, result, local, `static`, module, field, element
}

/// What an object variable holds (§6.1).
public enum ScriptObjectKind: String, Sendable, Hashable {
    case character, resource, hostObject
}

/// Array metadata (§16.6): element type, storage, fixedness, rank, bounds and the total element count — without elements. Read pages of
/// elements with `ScriptHostInstance.arrayElements(of:start:count:)`.
public struct ScriptArrayInfo: Sendable, Hashable {
    /// The element type name.
    public let elementType: String
    /// The array has storage (a dynamic array before `ReDim` or after `Erase` has none).
    public let isAllocated: Bool
    /// A fixed-size array (§5.2); for an array parameter, the fixedness of the array it refers to.
    public let isFixed: Bool
    /// The number of dimensions; 0 without storage.
    public let rank: Int
    /// The bounds of each dimension; nil without storage.
    public let bounds: [ScriptArrayBound]?
    /// The number of elements; 0 without storage.
    public let count: Int64
}

enum ScriptDebugFacts {
    static func reason(_ reason: SuspendReason) -> ScriptSuspendReason {
        switch reason {
        case .breakpoint: .breakpoint
        case .step: .step
        case .pause: .pause
        }
    }

    static func arrayInfo(_ array: ScriptArray) -> ScriptArrayInfo {
        var bounds: [ScriptArrayBound]?
        if array.hasStorage, let lower = array.lower {
            bounds = lower.indices.map { ScriptArrayBound(lower: Int(lower[$0]), upper: Int(array.upper($0))) }
        }
        return ScriptArrayInfo(elementType: array.element.name, isAllocated: array.hasStorage, isFixed: array.isFixed, rank: array.hasStorage ? array.rank : 0,
                               bounds: bounds, count: ScriptInstance.elementCount(array))
    }

    static func category(_ c: VariableCategory) -> ScriptVariableCategory {
        switch c {
        case .parameter: .parameter
        case .result: .result
        case .local: .local
        case .static: .static
        case .module: .module
        case .field: .field
        case .element: .element
        }
    }

    static func passing(_ p: ParameterPassing?) -> ScriptParameterPassing? {
        switch p {
        case .byVal?: .byVal
        case .byRef?: .byRef
        case .array?: .array
        case nil: nil
        }
    }

    static func variable(_ owner: ScriptHostInstance, _ v: ScriptVariableView) -> ScriptDebugVariable {
        var objectKind: ScriptObjectKind?
        var agent: CharacterAgent?
        switch v.object {
        case let c as CharacterHandle: objectKind = .character; agent = c.agent
        case is ResourceHandle: objectKind = .resource
        case is HostObjectHandle: objectKind = .hostObject
        default: break
        }
        return ScriptDebugVariable(name: v.name, type: v.type, value: v.scalar, object: v.object?.sourceName, children: v.children?.map { variable(owner, $0) },
                                   category: category(v.category), passing: passing(v.passing), isWithEvents: v.withEvents, declaration: v.declaration,
                                   objectKind: objectKind, agent: agent, array: v.array.map(arrayInfo), storage: v.array, owner: owner)
    }
}
