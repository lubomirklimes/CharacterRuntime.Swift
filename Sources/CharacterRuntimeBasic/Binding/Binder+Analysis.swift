// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// The direct effects of a procedure body or of a `Branch` (§7.4 static analysis, §9.4 write sets).
final class Effects {
    /// Storage units written directly (assignment, `Set`, `ReDim`, `Erase`, `For`, `Wait For` captures).
    var writes = Set<VariableSymbol>()
    /// Object variables used for ordinary operations (requests, property writes, `DismissBalloon`, host calls), §9.4.
    var leases = Set<VariableSymbol>()
    var writeSites: [VariableSymbol: ScriptNode] = [:]
    var leaseSites: [VariableSymbol: ScriptNode] = [:]
    var waits = Set<EventKind>()
    var calls: [CallSite] = []
    var doEvents: [ScriptNode] = []
    var ends: [ScriptNode] = []
}

/// A call of a script procedure: per parameter the argument kind and the variable whose storage the argument designates; `arguments` is
/// the argument expression written for each parameter (nil when omitted).
struct CallSite {
    let callee: ProcedureSymbol
    let kinds: [ArgumentKind]
    let roots: [VariableSymbol?]
    let syntax: ScriptNode
    let arguments: [ScriptNode?]
    init(_ callee: ProcedureSymbol, _ kinds: [ArgumentKind], _ roots: [VariableSymbol?], _ syntax: ScriptNode, _ arguments: [ScriptNode?]) {
        self.callee = callee; self.kinds = kinds; self.roots = roots; self.syntax = syntax; self.arguments = arguments
    }
}

/// What a procedure may do, directly or through the procedures it calls (fixed point over the static call graph).
final class ProcedureSummary {
    var writeParameter: [Bool]
    var leaseParameter: [Bool]
    /// Module variables and `Static` locals.
    var writes = Set<VariableSymbol>()
    var leases = Set<VariableSymbol>()
    var waits = Set<EventKind>()
    var doEvents = false
    var end = false
    init(_ parameters: Int) { writeParameter = Array(repeating: false, count: parameters); leaseParameter = Array(repeating: false, count: parameters) }
}

extension Binder {
    // ───────────────────────────── recording during binding ─────────────────────────────

    /// The effect sinks of the current position: the procedure and every enclosing `Branch`.
    func sinks() -> [Effects] {
        guard proc != nil else { return [] }
        return [procEffects] + contexts.compactMap(\.effects)
    }

    func recordWrite(_ target: BoundReference, _ at: ScriptNode) {
        guard let root = target.root else { return }
        for e in sinks() { e.writes.insert(root); if e.writeSites[root] == nil { e.writeSites[root] = at } }
    }

    func recordLease(_ target: BoundExpression, _ at: ScriptNode) {
        guard let root = (target as? BoundReference)?.root else { return }
        for e in sinks() { e.leases.insert(root); if e.leaseSites[root] == nil { e.leaseSites[root] = at } }
    }

    func recordCall(_ site: CallSite) {
        for e in sinks() { e.calls.append(site) }
        for c in contexts where c.kind == .for { c.calls.append(site) }
    }

    /// A value assigned with `Set` to storage of `root` (for the resolution of animation, state and resource names, §16.3).
    func recordSource(_ root: VariableSymbol, _ value: BoundExpression) {
        if value is BoundNothing { return }
        setSources[root, default: []].append(value)
    }

    /// Facts and environment resolution of `LoadCharacter`, `HostCharacter`, `LoadResource`, `LoadResString`.
    func resolveObjectName(_ intrinsic: Intrinsic, _ name: String, _ at: ScriptNode) {
        func add(_ list: inout [String], _ value: String) { if !list.contains(where: { ASCII.exactEquals($0, value) }) { list.append(value) } }
        switch intrinsic {
        case .loadCharacter:
            add(&loadCharacterIds, name)
            if let characters = env?.characters {
                if let c = characters.first(where: { ASCII.exactEquals($0.id, name) }) {
                    if c.isInvalid { report(Codes.characterInvalid, at, "The character \"\(name)\" cannot be read (CharacterScript.md §8.1, CharacterPack.md §7).") }
                } else {
                    report(Codes.characterUnresolved, at, "There is no character \"\(name)\" (CharacterScript.md §8.1).")
                }
            }
        case .hostCharacter:
            add(&hostCharacterNames, name)
            if let bound = env?.hostCharacters, !bound.contains(where: { ASCII.exactEquals($0, name) }) {
                report(Codes.hostObjectMissing, at, "The host binds no character named \"\(name)\" (CharacterScript.md §8.1, §10.1).")
            }
        case .loadResource:
            add(&loadResourceIds, name)
            if let resources = env?.resources, !resources.contains(where: { ASCII.exactEquals($0.id, name) }) {
                report(Codes.resourceUnresolved, at, "There is no resource \"\(name)\" (CharacterScript.md §10.3).")
            }
        case .loadResString:
            add(&loadResStringIds, name)
            if let all = env?.resources {
                let variants = all.filter { ASCII.exactEquals($0.id, name) }
                if variants.isEmpty { report(Codes.resourceUnresolved, at, "There is no resource \"\(name)\" (CharacterScript.md §10.3).") }
                else if let wrong = variants.first(where: { !Binder.isText($0.type) }) {
                    report(Codes.resourceType, at, "LoadResString reads text/plain or text/markdown resources; \"\(name)\" is \(wrong.type) (CharacterScript.md §10.3).")
                }
            }
        default: break
        }
    }

    static func isText(_ type: String) -> Bool { ASCII.equalsIgnoringCase(type, "text/plain") || ASCII.equalsIgnoringCase(type, "text/markdown") }
    static func isAudio(_ type: String) -> Bool { ASCII.equalsIgnoringCase(type, "audio/wav") || ASCII.equalsIgnoringCase(type, "audio/mpeg") }

    // ───────────────────────────── analyses ─────────────────────────────

    func analyze() {
        summarize()
        for p in procedures {
            let s = summaries[p]!
            p.mayWriteParameter = s.writeParameter
            p.mayWriteGlobals.formUnion(s.writes)
        }
        checkLoopVariables()
        checkParallels()
        checkHandlers()
        checkObservedTwice()
        checkRequests()
        checkUnused()
        checkStatePreempted()
        currentStatement = nil
    }

    /// The may-write / may-lease / waits / DoEvents / End fixed point over the call graph (§7.4, §9.4, §9.5).
    private func summarize() {
        for p in procedures {
            let s = ProcedureSummary(p.parameters.count)
            summaries[p] = s
            guard let e = procedureEffects[p] else { continue }
            for v in e.writes { _ = Binder.addUnit(p, s, v, write: true) }
            for v in e.leases { _ = Binder.addUnit(p, s, v, write: false) }
            s.waits.formUnion(e.waits)
            s.doEvents = !e.doEvents.isEmpty
            s.end = !e.ends.isEmpty
        }
        var changed = true
        while changed {
            changed = false
            for p in procedures {
                guard let e = procedureEffects[p] else { continue }
                let s = summaries[p]!
                for site in e.calls {
                    let c = summaries[site.callee]!
                    if Binder.merge(&s.writes, c.writes) { changed = true }
                    if Binder.merge(&s.leases, c.leases) { changed = true }
                    if Binder.merge(&s.waits, c.waits) { changed = true }
                    if c.doEvents && !s.doEvents { s.doEvents = true; changed = true }
                    if c.end && !s.end { s.end = true; changed = true }
                    for i in 0..<site.roots.count {
                        guard let root = site.roots[i] else { continue }
                        if c.writeParameter[i] && (site.kinds[i] == .reference || site.kinds[i] == .array) { if Binder.addUnit(p, s, root, write: true) { changed = true } }
                        if c.leaseParameter[i] { if Binder.addUnit(p, s, root, write: false) { changed = true } }
                    }
                }
            }
        }
    }

    private static func merge<T>(_ into: inout Set<T>, _ from: Set<T>) -> Bool {
        let before = into.count
        into.formUnion(from)
        return into.count != before
    }

    private static func addUnit(_ p: ProcedureSymbol, _ s: ProcedureSummary, _ v: VariableSymbol, write: Bool) -> Bool {
        if v.kind == .parameter && v.procedure === p {
            if write {
                if s.writeParameter[v.parameterIndex] { return false }
                s.writeParameter[v.parameterIndex] = true
            } else {
                if s.leaseParameter[v.parameterIndex] { return false }
                s.leaseParameter[v.parameterIndex] = true
            }
            return true
        }
        if v.kind == .module || v.kind == .static { return write ? s.writes.insert(v).inserted : s.leases.insert(v).inserted }
        return false
    }

    /// The storage units, object units and event kinds of a sink including those reached through its calls.
    private func expand(_ e: Effects) -> (writes: Set<VariableSymbol>, leases: Set<VariableSymbol>, waits: Set<EventKind>) {
        var writes = e.writes, leases = e.leases, waits = e.waits
        for site in e.calls {
            let c = summaries[site.callee]!
            writes.formUnion(c.writes); leases.formUnion(c.leases); waits.formUnion(c.waits)
            for i in 0..<site.roots.count {
                guard let root = site.roots[i] else { continue }
                if c.writeParameter[i] && (site.kinds[i] == .reference || site.kinds[i] == .array) { writes.insert(root) }
                if c.leaseParameter[i] { leases.insert(root) }
            }
        }
        return (writes, leases, waits)
    }

    /// `loop-variable-assigned` through a `ByRef` argument whose parameter the callee may write (§7.2, §7.4).
    private func checkLoopVariables() {
        for (variable, context) in forChecks {
            for site in context.calls {
                for i in 0..<site.roots.count {
                    if site.kinds[i] != .reference || site.roots[i] !== variable || !summaries[site.callee]!.writeParameter[i] { continue }
                    currentStatement = site.syntax
                    report(Codes.loopVariableAssigned, site.arguments[i] ?? site.syntax, "'\(site.callee.name)' may write its ByRef parameter '\(site.callee.parameters[i].name)', which receives the loop variable '\(variable.name)'; pass (\(variable.name)) or declare the parameter ByVal (CharacterScript.md §7.2, §7.4).")
                }
            }
        }
    }

    private static func bySpan(_ units: Set<VariableSymbol>) -> [VariableSymbol] {
        units.sorted { $0.span.start != $1.span.start ? $0.span.start < $1.span.start : ASCII.ordinalLess($0.name, $1.name) }
    }

    /// The static rules of `Parallel` (§9.4): `branch-assignment`, `character-conflict`, `event-observed-twice`, `invalid-in-branch`; and
    /// the write sets for the run-time alias check.
    private func checkParallels() {
        for (block, branchEffects) in parallels {
            let expanded = branchEffects.map(expand)
            for i in 0..<expanded.count { block.branches[i].writeSet.append(contentsOf: Binder.bySpan(expanded[i].writes)) }
            currentStatement = block.syntax
            let header = block.syntax.firstToken!
            for i in 0..<expanded.count {
                for j in (i + 1)..<max(i + 1, expanded.count) {
                    let shared = Binder.bySpan(expanded[i].writes.intersection(expanded[j].writes))
                    if !shared.isEmpty {
                        report(Codes.branchAssignment, header, "Branches \(i + 1) and \(j + 1) both write \(shared.map { "'\($0.name)'" }.joined(separator: ", ")); a storage unit may be written by one branch only (CharacterScript.md §9.4).",
                               related: Binder.sites(branchEffects[i].writeSites, branchEffects[j].writeSites, shared, block.branches[i], block.branches[j]))
                    }
                    let leased = Binder.bySpan(expanded[i].leases.intersection(expanded[j].leases))
                    if !leased.isEmpty {
                        report(Codes.characterConflict, header, "Branches \(i + 1) and \(j + 1) both use \(leased.map { "'\($0.name)'" }.joined(separator: ", ")) for requests, property writes or host calls; one object belongs to one branch (CharacterScript.md §9.4).",
                               related: Binder.sites(branchEffects[i].leaseSites, branchEffects[j].leaseSites, leased, block.branches[i], block.branches[j]))
                    }
                    let events = expanded[i].waits.intersection(expanded[j].waits).map(\.description).sorted(by: ASCII.ordinalLess)
                    if !events.isEmpty {
                        report(Codes.eventObservedTwice, header, "Branches \(i + 1) and \(j + 1) both wait for \(events.joined(separator: ", ")) (CharacterScript.md §9.4, §9.5).",
                               related: [block.branches[i].span, block.branches[j].span])
                    }
                }
            }
            for effects in branchEffects {
                for node in effects.doEvents + effects.ends {
                    currentStatement = node
                    report(Codes.invalidInBranch, node, "\(node is DoEventsStatement ? "DoEvents" : "End") is not allowed in a Parallel branch (CharacterScript.md §9.4).")
                }
                for site in effects.calls {
                    let s = summaries[site.callee]!
                    if !s.doEvents && !s.end { continue }
                    currentStatement = site.syntax
                    report(Codes.invalidInBranch, site.syntax, "'\(site.callee.name)' reaches \(s.doEvents ? "DoEvents" : "End"), which is not allowed in a Parallel branch or in a procedure called from one (CharacterScript.md §9.4).")
                }
            }
        }
    }

    private static func sites(_ a: [VariableSymbol: ScriptNode], _ b: [VariableSymbol: ScriptNode], _ units: [VariableSymbol], _ first: BoundBranch, _ second: BoundBranch) -> [SourceSpan] {
        let v = units[0]
        return [a[v]?.span ?? first.span, b[v]?.span ?? second.span]
    }

    /// `invalid-doevents`: `DoEvents` in a handler or in a procedure a handler calls (§9.5).
    private func checkHandlers() {
        for p in procedures {
            guard p.handledEvent != nil, let e = procedureEffects[p] else { continue }
            for node in e.doEvents {
                currentStatement = node
                report(Codes.invalidDoEvents, node, "DoEvents is not allowed in an event handler: handlers never run inside another handler (CharacterScript.md §9.5).")
            }
            for site in e.calls where summaries[site.callee]!.doEvents {
                currentStatement = site.syntax
                report(Codes.invalidDoEvents, site.syntax, "'\(site.callee.name)' reaches DoEvents, which is not allowed in an event handler or in a procedure called from one (CharacterScript.md §9.5).")
            }
        }
    }

    /// `event-observed-twice`: an event kind with a handler and a `Wait For` (§9.5).
    private func checkObservedTwice() {
        for (kind, at) in waits {
            guard let handler = handlers[kind] else { continue }
            currentStatement = at
            report(Codes.eventObservedTwice, at, "The event \(kind) has a handler (\(handler.name)); it cannot also be taken by Wait For (CharacterScript.md §9.5).", related: [handler.span])
        }
    }

    // ───────────────────────────── resolution of names (§16.3) ─────────────────────────────

    /// The ids of the characters (or resources) an expression may refer to, in order of first appearance; nil when unknown (parameters,
    /// host characters, computed objects).
    private func sources(_ e: BoundExpression, _ loader: Intrinsic, _ visiting: inout Set<VariableSymbol>) -> [String]? {
        if let call = e as? BoundIntrinsicCall, call.intrinsic == loader { return [call.name!] }
        if let w = e as? BoundWithReference { return sources(w.with.target, loader, &visiting) }
        guard let r = e as? BoundReference, let root = r.root else { return nil }
        if root.kind == .parameter || sourceUnknown.contains(root) { return nil }
        if !visiting.insert(root).inserted { return [] }
        var result: [String] = []
        for value in setSources[root] ?? [] {
            guard let inner = sources(value, loader, &visiting) else { return nil }
            for id in inner where !result.contains(where: { ASCII.exactEquals($0, id) }) { result.append(id) }
        }
        return result
    }

    /// Literal animation and state names against the characters, `Speak Audio:=` resources against their types (§16.3).
    private func checkRequests() {
        for (call, statement) in requestChecks {
            currentStatement = statement
            let member = call.member.character!
            if member == .speak {
                guard let resources = env?.resources, let audio = call.arguments[1] else { continue }
                var visiting = Set<VariableSymbol>()
                guard let ids = sources(audio, .loadResource, &visiting) else { continue }
                for id in ids {
                    if let wrong = resources.first(where: { ASCII.exactEquals($0.id, id) && !Binder.isAudio($0.type) }) {
                        report(Codes.resourceType, audio.syntax, "Speak plays audio/wav or audio/mpeg resources; \"\(id)\" is \(wrong.type) (CharacterScript.md §10.3).")
                    }
                }
                continue
            }
            guard let characters = env?.characters else { continue }
            let argument = call.arguments[0]!
            let isPlay = member == .play
            guard let constant = argument.constant else {
                warn(Codes.uncheckedName, argument.syntax, "The \(isPlay ? "animation" : "state") name is computed and cannot be checked (CharacterScript.md §16.3).")
                continue
            }
            var visiting = Set<VariableSymbol>()
            guard let candidates = sources(call.target, .loadCharacter, &visiting), !candidates.isEmpty else { continue }
            let described = candidates.compactMap { id in characters.first { ASCII.exactEquals($0.id, id) } }
            if described.isEmpty { continue }
            let name = constant.stringValue ?? ""
            func has(_ names: [String], _ n: String) -> Bool { names.contains { ASCII.equalsIgnoringCase($0, n) } }
            let list = described.map { "\"\($0.id)\"" }.joined(separator: ", ")
            if described.allSatisfy({ !has(isPlay ? $0.animations : $0.states, name) }) {
                report(isPlay ? Codes.unknownAnimation : Codes.unknownState, argument.syntax, "\(list) has no \(isPlay ? "animation" : "state") \"\(name)\" (CharacterScript.md §8.3).")
            } else if described.allSatisfy({ has(isPlay ? $0.unavailableAnimations : $0.unusableStates, name) }) {
                report(isPlay ? Codes.unavailableAnimation : Codes.stateUnusable, argument.syntax, "The \(isPlay ? "animation" : "state") \"\(name)\" cannot be played by \(list) (CharacterScript.md §8.3).")
            }
        }
    }

    // ───────────────────────────── warnings ─────────────────────────────

    /// `unused-variable`: a declared variable that is never referenced.
    private func checkUnused() {
        for v in moduleVariables + locals {
            // a declaration with missing-type gives no unused-variable follow-on (§16.3)
            if v.referenced || (v.declaration as? VariableDeclarator)?.typeName == nil { continue }
            currentStatement = v.declaration.parent
            diagnostics.append(ScriptDiagnostic(Codes.unusedVariable, .warning, v.span, "The variable '\(v.name)' is never used.", statementId: Binder.statementIdOf(currentStatement)))
        }
    }

    /// `state-preempted` (§9.1 case 6, decision D-17): a `PlayState` followed in the same block by a request on the same character with no
    /// other blocking statement in between.
    private func checkStatePreempted() {
        for p in procedures {
            guard let body = p.body else { continue }
            for block in Binder.blocks(body) {
                let statements = block.statements
                for i in 0..<statements.count {
                    guard let call = statements[i] as? BoundCallStatement, let state = call.call as? BoundMemberCall, state.member.character == .playState else { continue }
                    let key = Binder.targetKey(state.target)
                    var j = i + 1
                    while j < statements.count {
                        let next = statements[j]
                        j += 1
                        if let callStatement = next as? BoundCallStatement, let call = callStatement.call as? BoundMemberCall {
                            if call.member.isRequest {
                                if Binder.targetKey(call.target) == key && !Binder.containsCall(call.target) && call.arguments.allSatisfy({ $0 == nil || !Binder.containsCall($0!) }) {
                                    currentStatement = statements[i].syntax
                                    warn(Codes.statePreempted, statements[i].syntax, "The state starts and is preempted at once by the next request of the same character (CharacterScript.md §9.1 case 6).")
                                }
                                break
                            }
                            if call.member.character == .dismissBalloon && !Binder.containsCall(call.target) { continue }
                            break
                        }
                        if next is BoundAssignment || next is BoundSet || next is BoundPropertyAssignment || next is BoundRaiseEvent,
                           !Binder.expressions(next).contains(where: Binder.containsCall) { continue }
                        break
                    }
                }
            }
        }
    }

    private static func targetKey(_ e: BoundExpression) -> String {
        if let w = e as? BoundWithReference { return "with#\(w.slot)" }
        return e.syntax.tokens().map { ASCII.upper($0.canonicalText) }.joined(separator: " ")
    }

    /// A block and every block nested in its statements.
    static func blocks(_ block: BoundBlock) -> [BoundBlock] {
        var result: [BoundBlock] = []
        collectBlocks(block, &result)
        return result
    }

    private static func collectBlocks(_ block: BoundBlock, _ result: inout [BoundBlock]) {
        result.append(block)
        for s in block.statements {
            let inner: [BoundBlock]
            switch s {
            case let i as BoundIf: inner = i.clauses.map(\.body) + (i.elseBlock.map { [$0] } ?? [])
            case let sel as BoundSelect: inner = sel.cases.map(\.body) + (sel.elseCase.map { [$0.body] } ?? [])
            case let f as BoundFor: inner = [f.body]
            case let d as BoundDo: inner = [d.body]
            case let w as BoundWith: inner = [w.body]
            case let par as BoundParallel: inner = par.branches.map(\.body)
            default: inner = []
            }
            for b in inner { collectBlocks(b, &result) }
        }
    }

    private static func expressions(_ s: BoundStatement) -> [BoundExpression] {
        switch s {
        case let a as BoundAssignment: [a.target, a.value]
        case let set as BoundSet: [set.target, set.value]
        case let p as BoundPropertyAssignment: [p.target, p.value]
        case let r as BoundRaiseEvent: r.arguments
        default: []
        }
    }

    /// True when evaluating the expression may block or run script code (a procedure or host call).
    static func containsCall(_ e: BoundExpression) -> Bool {
        switch e {
        case is BoundProcedureCall, is BoundMemberCall, is BoundUnchecked: return true
        case let c as BoundConversion: return containsCall(c.operand)
        case let u as BoundUnary: return containsCall(u.operand)
        case let b as BoundBinary: return containsCall(b.left) || containsCall(b.right)
        case let i as BoundIs: return containsCall(i.left) || containsCall(i.right)
        case let b as BoundBuiltinCall: return b.arguments.contains(where: containsCall)
        case let c as BoundIntrinsicCall: return c.arguments.contains { $0.map(containsCall) == true }
        case let p as BoundPropertyRead: return containsCall(p.target)
        case let r as BoundElementReference: return containsCall(r.array) || r.indexes.contains(where: containsCall)
        case let f as BoundFieldReference: return containsCall(f.record)
        default: return false
        }
    }
}
