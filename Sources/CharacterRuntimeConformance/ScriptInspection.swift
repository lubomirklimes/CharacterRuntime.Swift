// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): ScriptInspection.cs.

import CharacterRuntimeCore
import CharacterRuntimeScript

/// The `debugInspect` step of `script-run` (Conformance.md §13.5 *Inspection*): records the execution contexts, the frames of the
/// requested contexts, the module variables and pages of array elements through the public inspection operations of CS §16.6, in
/// canonical form. It only reads; the run continues exactly as without the step.
enum ScriptInspection {
    static func record(_ index: Int, _ instance: ScriptHostInstance, _ step: CValue, agentName: (CharacterAgent) throws -> String) throws -> CValue {
        for key in step.object?.keys.sorted() ?? [] where !["op", "instance", "frames", "module", "elements"].contains(key) {
            throw ConformanceError("fixture", "Unknown debugInspect member: " + key)
        }
        let contexts = try instance.executionContexts()
        var frames = [CValue]()
        for request in In.listOrEmpty(step, "frames") {
            let context = try find(contexts, request)
            var list = [CValue]()
            if let context {
                for f in try instance.frames(context) {
                    list.append(.object(["procedure": .string(f.procedure), "statement": .int(Int64(f.statement)),
                                         "variables": try variables(f.variables, agentName)]))
                }
            }
            frames.append(.object(["execution": .int(try In.int(request, "execution")), "branch": try path(request), "frames": .list(list)]))
        }
        let module: CValue = In.flag(step, "module") ? try variables(try instance.moduleVariables(includeElements: false), agentName) : .null
        var elements = [CValue]()
        for request in In.listOrEmpty(step, "elements") {
            let name = try In.text(request, "variable")
            var variable: ScriptDebugVariable?
            if request["execution"] != nil {
                guard let context = try find(contexts, request) else {
                    throw ConformanceError("fixture", "An element page names a context that does not exist.")
                }
                let all = try instance.frames(context)
                let frame = Int(In.int(request, "frame", 0))
                guard all.indices.contains(frame) else { throw ConformanceError("fixture", "An element page names a frame that does not exist.") }
                variable = all[frame].variables.first { $0.name == name }
            } else {
                variable = try instance.moduleVariables(includeElements: false).first { $0.name == name }
            }
            for field in In.listOrEmpty(request, "fields") {
                guard let fieldName = field.string else { throw ConformanceError("fixture", "'fields' lists field names.") }
                variable = variable?.children?.first { $0.name == fieldName }
            }
            guard let array = variable, array.array != nil else {
                throw ConformanceError("fixture", "An element page names a variable that is not an array.")
            }
            let page = try instance.arrayElements(of: array, start: Int(In.int(request, "start", 0)), count: Int(try In.int(request, "count")))
            elements.append(try variables(page, agentName))
        }
        return .object(["step": .int(Int64(index)), "suspended": .bool(instance.isSuspended), "suspendPending": .bool(instance.isSuspendPending),
                        "contexts": .list(try contexts.map(context)), "frames": .list(frames), "module": module, "elements": .list(elements)])
    }

    static func path(_ request: CValue) throws -> CValue {
        .list(try In.listOrEmpty(request, "branch").map {
            guard let n = $0.int else { throw ConformanceError("fixture", "A branch path lists statement ids.") }
            return .int(n)
        })
    }

    static func ints(_ list: [Int]) -> CValue { .list(list.map { .int(Int64($0)) }) }

    static func find(_ contexts: [ScriptExecutionContext], _ request: CValue) throws -> ScriptExecutionContext? {
        let execution = try In.int(request, "execution")
        let branch = try path(request)
        return contexts.first { Int64($0.execution.id) == execution && ints($0.branch) == branch }
    }

    static func context(_ c: ScriptExecutionContext) throws -> CValue {
        .object([
            "execution": .int(Int64(c.execution.id)), "branch": ints(c.branch), "kind": .string(c.kind.rawValue),
            "parent": c.parent.map(ints) ?? .null,
            "parallel": c.parallel.map { .object(["statement": .int(Int64($0.statement)), "any": .bool($0.isAny), "index": .int(Int64($0.position))]) } ?? .null,
            "state": .string(c.state.rawValue), "wait": c.wait.map { .string($0.rawValue) } ?? .null,
            "until": try c.wakeTimeMs.map { .int(try Canonical.milli($0)) } ?? .null,
            "procedure": c.procedure.map(CValue.string) ?? .null, "statement": c.statement.map { .int(Int64($0)) } ?? .null,
            "suspension": .bool(c.isSuspension),
            "callStack": .list(c.callStack.map { .object(["procedure": .string($0.procedure), "statement": $0.statement.map { .int(Int64($0)) } ?? .null]) }),
        ])
    }

    static func variables(_ list: [ScriptDebugVariable], _ agentName: (CharacterAgent) throws -> String) throws -> CValue {
        .list(try list.map { try variable($0, agentName) })
    }

    static func variable(_ v: ScriptDebugVariable, _ agentName: (CharacterAgent) throws -> String) throws -> CValue {
        .object([
            "name": .string(v.name), "type": .string(v.type), "category": .string(v.category.rawValue),
            "passing": v.passing.map { .string($0.rawValue) } ?? .null, "withEvents": .bool(v.isWithEvents),
            "line": v.declaration.map { .int(Int64($0.startLine)) } ?? .null, "column": v.declaration.map { .int(Int64($0.startColumn)) } ?? .null,
            "value": try value(v, agentName),
        ])
    }

    static func value(_ v: ScriptDebugVariable, _ agentName: (CharacterAgent) throws -> String) throws -> CValue {
        if let a = v.array {
            return .object(["array": .object([
                "elementType": .string(a.elementType), "allocated": .bool(a.isAllocated), "fixed": .bool(a.isFixed), "rank": .int(Int64(a.rank)),
                "bounds": a.bounds.map { .list($0.map { .list([.int(Int64($0.lower)), .int(Int64($0.upper))]) }) } ?? .null, "count": .int(a.count),
            ])])
        }
        if let scalar = v.value { return TypedValues.toTyped(scalar) }
        if let fields = v.children { return .object(["fields": try variables(fields, agentName)]) }
        switch v.objectKind {
        case .character?:
            guard let agent = v.agent else { throw ConformanceError("runner", "A character variable without an agent.") }
            return .object(["character": .string(try agentName(agent))])
        case .resource?: return .object(["resource": v.object.map(CValue.string) ?? .null])
        case .hostObject?: return .object(["hostObject": v.object.map(CValue.string) ?? .null])
        case nil: return .null
        }
    }
}
