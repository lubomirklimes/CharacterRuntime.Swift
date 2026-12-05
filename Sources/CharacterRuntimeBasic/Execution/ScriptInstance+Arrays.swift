// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

extension ScriptInstance {
    static let maxRank = 8

    /// One `ReDim [Preserve]` item, with the order of checks of §5.2: (1) the bounds were evaluated, left to right; (2) a locked array or
    /// a fixed-size array received as a parameter: 10; (3) rank outside 1 … 8 or an upper bound below its lower bound: 9; (4) for
    /// `Preserve`, a change other than the last upper bound: 9; (5) the per-array element limit: 7; (6) the storage limits: 7. A failing
    /// item leaves its array exactly as it was (nothing is allocated before the checks pass).
    func reDim(_ array: ScriptArray, preserve requested: Bool, _ lower: [Int64], _ upper: [Int64]) throws {
        if array.locks > 0 || array.isFixed { throw ScriptRuntimeError(ScriptErrors.arrayLocked) }
        let rank = lower.count
        if rank < 1 || rank > ScriptInstance.maxRank { throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange) }
        for d in 0..<rank where upper[d] < lower[d] { throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange) }
        let preserve = requested && array.hasStorage
        if preserve {
            if array.rank != rank { throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange) }
            for d in 0..<rank where lower[d] != Int64(array.lower![d]) || d < rank - 1 && upper[d] != Int64(array.upper(d)) {
                throw ScriptRuntimeError(ScriptErrors.subscriptOutOfRange)
            }
        }
        let maxElements = Int64(limits.maxArrayElements)
        var count: Int64 = 1
        var length = [Int32]()
        for d in 0..<rank {
            let n = upper[d] - lower[d] + 1   // bounds are Long: no overflow in 64 bits
            if n > maxElements || count > maxElements / n { throw ScriptRuntimeError(ScriptErrors.outOfMemory) }
            count *= n
            length.append(Int32(n))
        }
        if count > maxElements { throw ScriptRuntimeError(ScriptErrors.outOfMemory) }
        let elementCells = array.element.cells
        let oldCells = StorageOps.saturating(Int64(array.elements?.count ?? 0), elementCells)
        let newCells = StorageOps.saturating(count, elementCells)
        work(oldCells)   // the old storage is scanned (and copied by Preserve)
        let oldStrings = array.elements.map { StorageOps.elementStrings($0) } ?? 0
        var keptStrings: Int64 = 0
        var oldLast = 0, rows = 0
        let newLast = Int(length[rank - 1])
        if preserve, let old = array.elements {
            oldLast = Int(array.length![rank - 1])
            rows = old.count / oldLast
            let keep = min(oldLast, newLast)
            if !StorageOps.isFlat(old.slots) { for row in 0..<rows { keptStrings += StorageOps.strings(old.slots[(row * oldLast)..<(row * oldLast + keep)]) } }
        }
        try account.check(newCells - oldCells, keptStrings - oldStrings)
        work(newCells)   // the new storage is allocated
        let elements = StorageOps.newElements(array.element, Int(count))
        let discarded = array.elements
        let keep = min(oldLast, newLast)
        if preserve, let old = discarded {
            for row in 0..<rows {
                for k in 0..<keep { elements.slots[row * newLast + k] = old.slots[row * oldLast + k] }
            }
        }
        array.setStorage(lower.map { Int32(truncatingIfNeeded: $0) }, length, elements)
        account.apply(newCells - oldCells, keptStrings - oldStrings)
        // arrays inside the discarded elements are no longer storage of the instance (§16.6 inspection refuses them)
        if let old = discarded, StorageOps.holdsArrays(array.element) {
            if preserve {
                for row in 0..<rows where keep < oldLast { StorageOps.markReleased(old.slots[(row * oldLast + keep)..<(row * oldLast + oldLast)]) }
            } else {
                StorageOps.markReleased(old.slots)
            }
        }
    }

    /// One `Erase` target (§5.2): a locked array is error 10; a fixed-size array is reset in place (error 10 when it was received as a
    /// parameter); a dynamic array loses its storage.
    func erase(_ array: ScriptArray, isParameter: Bool) throws {
        if array.locks > 0 || array.isFixed && isParameter { throw ScriptRuntimeError(ScriptErrors.arrayLocked) }
        guard let elements = array.elements else { return }
        work(StorageOps.saturating(Int64(elements.count), array.element.cells))
        let strings = StorageOps.elementStrings(elements)
        if array.isFixed {
            StorageOps.reset(elements, array.element)
            account.apply(0, -strings)
        } else {
            account.release(StorageOps.saturating(Int64(elements.count), array.element.cells), strings)
            array.setStorage(nil, nil, nil)
            if StorageOps.holdsArrays(array.element) { StorageOps.markReleased(elements.slots) }
        }
    }

    /// Array assignment `a = b` (§5.2): lock (10), then §17.1 (7); the target receives a copy of the source's bounds and elements (records
    /// by value, objects by reference); a source without storage leaves the target without storage.
    func assignArray(_ target: ScriptArray, _ source: ScriptArray) throws {
        if target.locks > 0 || target.isFixed { throw ScriptRuntimeError(ScriptErrors.arrayLocked) }
        if target === source { return }
        let oldCells = StorageOps.saturating(Int64(target.elements?.count ?? 0), target.element.cells)
        let newCells = StorageOps.saturating(Int64(source.elements?.count ?? 0), source.element.cells)
        work(oldCells)
        work(newCells)
        let oldStrings = target.elements.map { StorageOps.elementStrings($0) } ?? 0
        let newStrings = source.elements.map { StorageOps.elementStrings($0) } ?? 0
        try account.check(newCells - oldCells, newStrings - oldStrings)
        let discarded = target.elements
        if let elements = source.elements { target.setStorage(source.lower, source.length, StorageOps.cloneElements(elements)) }
        else { target.setStorage(nil, nil, nil) }
        account.apply(newCells - oldCells, newStrings - oldStrings)
        if let old = discarded, StorageOps.holdsArrays(target.element) { StorageOps.markReleased(old.slots) }
    }
}

/// `ReDim [Preserve]` (§5.2), item by item: the target's path, then its bounds (left to right), then the checks and the allocation.
final class ReDimTask: Resumable {
    let act: Activation
    let r: BoundReDim
    var item = 0
    var pc = 0
    var path: [Slot] = []
    var lower: [Int64] = []
    var upper: [Int64] = []
    init(_ act: Activation, _ r: BoundReDim) { self.act = act; self.r = r }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            switch pc {
            case 0:   // the next item: its path
                if item >= r.items.count { fiber.flow = .normal; return .done }
                pc = 1
                if try x.prepareOrPush(act, r.items[item].target) { return .call }
            case 1:
                path = fiber.path
                lower = []; upper = []
                pc = 2
            case 2:   // the next bound: its lower bound
                let bounds = r.items[item].bounds
                if upper.count >= bounds.count { pc = 5; continue }
                pc = 3
                if let lo = bounds[upper.count].lower {
                    if try x.evalOrPush(act, lo) { return .call }
                } else {
                    fiber.acc = .value(.long(0))
                }
            case 3:
                lower.append(Int64(fiber.acc.value.longValue ?? 0))
                pc = 4
                if try x.evalOrPush(act, r.items[item].bounds[upper.count].upper) { return .call }
            case 4:
                upper.append(Int64(fiber.acc.value.longValue ?? 0))
                pc = 2
            default:
                act.statement = r.id
                let array = try x.resolvePath(act, r.items[item].target, path).location.slot.array
                try x.reDim(array, preserve: r.preserve, lower, upper)
                item += 1
                pc = 0
            }
        }
    }
}

/// `Erase` (§5.2), target by target.
final class EraseTask: Resumable {
    let act: Activation
    let e: BoundErase
    var k = 0
    var pc = 0
    init(_ act: Activation, _ e: BoundErase) { self.act = act; self.e = e }

    override func step(_ x: ScriptInstance) throws -> Next {
        let fiber = act.fiber
        while true {
            if pc == 0 {
                if k >= e.targets.count { fiber.flow = .normal; return .done }
                pc = 1
                if try x.prepareOrPush(act, e.targets[k]) { return .call }
            }
            act.statement = e.id
            let target = e.targets[k]
            let array = try x.resolvePath(act, target, fiber.path).location.slot.array
            try x.erase(array, isParameter: ScriptInstance.isArrayParameter(target))
            k += 1
            pc = 0
        }
    }
}
