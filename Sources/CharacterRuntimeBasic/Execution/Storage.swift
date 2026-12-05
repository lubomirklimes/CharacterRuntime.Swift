// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

// Interpreter-managed storage (CharacterScript.md §7.4 "Representation", §5.2, §5.3, §17.1). Every storage cell is one Slot: a scalar
// value, an object handle, or — for the locations that own compound storage — the record or the array variable it holds. Slots live in
// containers (`SlotStore`: module storage, static storage, frames, array storage, record fields); a location is a container and an
// index. There are no native addresses, no `inout` and no unsafe pointers: a reference is a Location plus the storage unit it belongs to
// and the arrays it locks, so aliasing is explicit and survives suspension.

/// One value or storage cell. `.reference` appears only in the frame slot of a reference parameter and in a record `With` holder.
package enum Slot {
    case value(ScriptValue)
    /// An object handle, or nil for `Nothing` (also the default of a slot that holds no value).
    case object(ScriptObject?)
    case record(ScriptRecord)
    case array(ScriptArray)
    case reference(Reference)

    package nonisolated(unsafe) static let nothing = Slot.object(nil)
    static let noValue = ScriptValue.boolean(false)

    /// The scalar value (the binder guarantees the slot holds one where this is read).
    @inline(__always) package var value: ScriptValue {
        if case .value(let v) = self { return v }
        return Slot.noValue
    }
    @inline(__always) package var object: ScriptObject? {
        if case .object(let o) = self { return o }
        return nil
    }
    @inline(__always) package var record: ScriptRecord {
        if case .record(let r) = self { return r }
        preconditionFailure("CharacterScript: a record slot was expected (the program is not executable).")
    }
    @inline(__always) package var array: ScriptArray {
        if case .array(let a) = self { return a }
        preconditionFailure("CharacterScript: an array slot was expected (the program is not executable).")
    }
    @inline(__always) var recordOrNil: ScriptRecord? { if case .record(let r) = self { return r }; return nil }
}

/// A container of slots (§7.4 "Representation"): compared by identity.
package final class SlotStore {
    package var slots: [Slot]
    package init(_ slots: [Slot]) { self.slots = slots }
    package init(count: Int) { slots = Array(repeating: .nothing, count: count) }
    @inline(__always) package var count: Int { slots.count }
}

/// A location: a slot of a container.
package struct Location {
    package let store: SlotStore
    package let index: Int
    @inline(__always) package init(_ store: SlotStore, _ index: Int) { self.store = store; self.index = index }
    @inline(__always) package var slot: Slot {
        get { store.slots[index] }
        nonmutating set { store.slots[index] = newValue }
    }
}

/// A storage unit of §9.4 (a root variable's location: a module or static slot, or a frame slot), compared by identity.
package struct StorageUnit: Hashable {
    let store: ObjectIdentifier
    let index: Int
    init(_ store: SlotStore, _ index: Int) { self.store = ObjectIdentifier(store); self.index = index }
}

/// A record value (§5.3): its fields in declaration order. A record belongs to exactly one location; assignment copies field by field
/// into the target's own record, so references to its fields stay valid.
package final class ScriptRecord {
    package let type: RecordType
    package let fields: SlotStore
    init(_ type: RecordType, _ fields: SlotStore) { self.type = type; self.fields = fields }
}

/// An array variable (§5.2): fixed-size (storage from the start) or dynamic (storage after `ReDim`). Element indexes are flattened; the
/// layout is not observable. `locks` counts the live references into its elements.
package final class ScriptArray {
    package let element: BoundType
    package let isFixed: Bool
    package private(set) var lower: [Int32]?
    package private(set) var length: [Int32]?
    package private(set) var elements: SlotStore?
    package var locks = 0
    /// The storage is no longer part of the instance (its frame ended, or the element or record holding it was discarded): the debugger
    /// refuses to read it (§16.6). Set where the storage accounting releases it; never reset.
    package internal(set) var isReleased = false
    init(_ element: BoundType, _ isFixed: Bool) { self.element = element; self.isFixed = isFixed }
    package var hasStorage: Bool { elements != nil }
    package var rank: Int { lower?.count ?? 0 }
    package func upper(_ dimension: Int) -> Int32 {
        Int32(truncatingIfNeeded: Int64(lower![dimension]) + Int64(length![dimension]) - 1)
    }
    func setStorage(_ lower: [Int32]?, _ length: [Int32]?, _ elements: SlotStore?) {
        self.lower = lower; self.length = length; self.elements = elements
    }
}

/// A reference (§7.4): the location a `ByRef` or array parameter (or a record `With`) refers to, the storage unit it belongs to (for the
/// `Parallel` write sets, §9.4) and the arrays it locks while alive (§5.2). Locks are taken when the reference is created and released
/// exactly once by `release()`.
package final class Reference {
    private let locks: [ScriptArray]
    private var released = false
    package let location: Location
    package let unit: StorageUnit

    init(_ location: Location, _ unit: StorageUnit, _ locks: [ScriptArray]) {
        self.location = location; self.unit = unit; self.locks = locks
        for a in locks { a.locks += 1 }
    }

    /// A new reference to the same location (passing a reference parameter on, §7.4), with its own locks.
    func clone() -> Reference { Reference(location, unit, locks) }

    func release() {
        if released { return }
        released = true
        for a in locks { a.locks -= 1 }
    }
}

/// The length of a string in Unicode scalar values (§17.1 string data, §17 string length).
@inline(__always) func scalarLength(_ s: String) -> Int64 {
    let n = s.utf8.count
    if n == 0 { return 0 }
    return Int64(s.unicodeScalars.count)
}

/// Default values, copies and the accounting walks of §17.1.
enum StorageOps {
    /// The default-initialized storage of a type (§5.1): 0, False, "", Nothing; records and fixed-size arrays recursively; a dynamic
    /// array without storage.
    static func defaultSlot(_ type: BoundType) -> Slot {
        if let s = type as? ScalarType { return .value(.defaultValue(s.scalar)) }
        if let r = type as? RecordType { return .record(newRecord(r)) }
        if let a = type as? ArrayType { return .array(newArray(a)) }
        return .nothing
    }

    static func newRecord(_ type: RecordType) -> ScriptRecord {
        let fields = type.fields
        var slots = [Slot]()
        slots.reserveCapacity(fields.count)
        for f in fields { slots.append(defaultSlot(f.type)) }
        return ScriptRecord(type, SlotStore(slots))
    }

    static func newArray(_ type: ArrayType) -> ScriptArray {
        let array = ScriptArray(type.element, type.isFixed == true)
        if type.isFixed == true, let bounds = type.bounds {
            let lower = bounds.map { $0.lower }
            let length = bounds.map { Int32(truncatingIfNeeded: Int64($0.upper) - Int64($0.lower) + 1) }
            array.setStorage(lower, length, newElements(type.element, Int(clamping: type.elementCount)))
        }
        return array
    }

    static func newElements(_ element: BoundType, _ count: Int) -> SlotStore {
        if let s = element as? ScalarType { return SlotStore(Array(repeating: .value(.defaultValue(s.scalar)), count: count)) }
        if element is ObjectType || element is NothingType { return SlotStore(count: count) }
        var slots = [Slot]()
        slots.reserveCapacity(count)
        for _ in 0..<count { slots.append(defaultSlot(element)) }
        return SlotStore(slots)
    }

    /// The string data (§17.1) held by a slot, recursively: the scalar values of its strings.
    static func strings(_ slot: Slot) -> Int64 {
        switch slot {
        case .value(let v): if let s = v.stringValue { return scalarLength(s) }; return 0
        case .record(let r): return strings(r.fields)
        case .array(let a): if let e = a.elements { return elementStrings(e) }; return 0
        default: return 0
        }
    }

    /// `strings(slot)` for storage being released (a frame's slots and temporaries): the same walk, also marking every array it reaches as
    /// released (`ScriptArray.isReleased`).
    static func releasing(_ slot: Slot) -> Int64 {
        switch slot {
        case .value(let v): if let s = v.stringValue { return scalarLength(s) }; return 0
        case .record(let r): return releasing(r.fields)
        case .array(let a):
            a.isReleased = true
            if let e = a.elements, !isFlat(e.slots) { return releasing(e) }
            return 0
        default: return 0
        }
    }

    static func releasing(_ store: SlotStore) -> Int64 {
        var total: Int64 = 0
        for s in store.slots { total &+= releasing(s) }
        return total
    }

    /// The type holds arrays inside its values (a record with a fixed-size array field, directly or in a nested record).
    static func holdsArrays(_ type: BoundType) -> Bool {
        guard let r = type as? RecordType else { return false }
        return r.fields.contains { $0.type is ArrayType || holdsArrays($0.type) }
    }

    /// Marks the arrays inside discarded elements as released (only called when `holdsArrays` of the element type).
    static func markReleased<S: Sequence>(_ slots: S) where S.Element == Slot {
        for s in slots {
            switch s {
            case .record(let r): markReleased(r.fields.slots)
            case .array(let a):
                a.isReleased = true
                if let e = a.elements { markReleased(e.slots) }
            default: break
            }
        }
    }

    /// The string data of an array storage. Its slots are homogeneous (one element type): when the first holds no string, record or array, none does.
    @inline(__always) static func isFlat(_ slots: [Slot]) -> Bool {
        guard let first = slots.first else { return true }
        switch first {
        case .value(let v): return v.stringValue == nil
        case .record, .array: return false
        default: return true
        }
    }

    static func elementStrings(_ store: SlotStore) -> Int64 {
        if isFlat(store.slots) { return 0 }
        return strings(store)
    }

    /// The string data of a container slot by slot (record fields, frames: heterogeneous).
    static func strings(_ store: SlotStore) -> Int64 {
        var total: Int64 = 0
        for s in store.slots { total &+= strings(s) }
        return total
    }

    static func strings(_ slots: ArraySlice<Slot>) -> Int64 {
        var total: Int64 = 0
        for s in slots { total &+= strings(s) }
        return total
    }

    /// The storage cells (§17.1) of the current contents of a slot of the given type (a dynamic array: its current storage).
    static func cells(_ type: BoundType, _ slot: Slot) -> Int64 {
        if let a = type as? ArrayType {
            if case .array(let array) = slot, let e = array.elements { return saturating(Int64(e.count), a.element.cells) }
            return 0
        }
        return type.cells
    }

    static func saturating(_ a: Int64, _ b: Int64) -> Int64 {
        if a == 0 || b == 0 { return 0 }
        return a > Int64.max / b ? Int64.max : a * b
    }

    /// Copies a record value into an existing record of the same type (§5.3: by value, recursively; object fields copy the reference;
    /// fixed-size array fields copy their elements). The caller has accounted for the string data.
    static func copyInto(_ target: ScriptRecord, _ source: ScriptRecord) {
        if target === source { return }
        copyFields(target.fields, source.fields)
    }

    private static func copyStore(_ to: SlotStore, _ from: SlotStore) {
        let n = to.count
        // a fixed-size array field of scalars or objects: the whole storage at once (the same element type, the same length)
        if n == from.count, n > 1, from.slots.first.map({ if case .record = $0 { return false }; if case .array = $0 { return false }; return true }) == true,
           to.slots.first.map({ if case .record = $0 { return false }; if case .array = $0 { return false }; return true }) == true {
            to.slots = from.slots
            return
        }
        copyFields(to, from)
    }

    /// Element by element (record fields are heterogeneous).
    private static func copyFields(_ to: SlotStore, _ from: SlotStore) {
        let n = to.count
        for i in 0..<n {
            switch to.slots[i] {
            case .record(let r): copyInto(r, from.slots[i].record)
            case .array(let a):
                if let target = a.elements, let source = from.slots[i].array.elements { copyStore(target, source) }
            default: to.slots[i] = from.slots[i]
            }
        }
    }

    /// A detached deep copy of a slot's contents (array assignment, temporaries, function results).
    static func clone(_ source: Slot) -> Slot {
        switch source {
        case .record(let r): return .record(cloneRecord(r))
        case .array(let a): return .array(cloneArray(a))
        default: return source
        }
    }

    static func cloneRecord(_ r: ScriptRecord) -> ScriptRecord { ScriptRecord(r.type, cloneFields(r.fields)) }

    static func cloneArray(_ a: ScriptArray) -> ScriptArray {
        let copy = ScriptArray(a.element, a.isFixed)
        if let e = a.elements { copy.setStorage(a.lower, a.length, cloneElements(e)) }
        return copy
    }

    /// A deep copy of an array storage (homogeneous: scalars or objects are copied at once).
    static func cloneElements(_ elements: SlotStore) -> SlotStore {
        if let first = elements.slots.first {
            switch first {
            case .record, .array: break
            default: return SlotStore(elements.slots)
            }
        }
        return cloneFields(elements)
    }

    /// A deep copy slot by slot.
    static func cloneFields(_ elements: SlotStore) -> SlotStore {
        var copy = elements.slots
        for i in copy.indices {
            switch copy[i] {
            case .record, .array: copy[i] = clone(copy[i])
            default: break
            }
        }
        return SlotStore(copy)
    }

    /// Resets every element of an array storage to its default, in place (fixed-size `Erase`, §5.2).
    static func reset(_ elements: SlotStore, _ element: BoundType) {
        for i in 0..<elements.count { resetSlot(elements, i, element) }
    }

    private static func resetSlot(_ store: SlotStore, _ index: Int, _ type: BoundType) {
        switch store.slots[index] {
        case .record(let r):
            let fields = r.type.fields
            for i in 0..<r.fields.count { resetSlot(r.fields, i, fields[i].type) }
        case .array(let a):
            if let e = a.elements { reset(e, a.element) } else { store.slots[index] = defaultSlot(type) }
        default: store.slots[index] = defaultSlot(type)
        }
    }

    /// Replaces every reference to `target` in the slots by `Nothing` (§8.2 `Unload`), recursively.
    static func clearObject(_ store: SlotStore, _ target: ScriptObject, _ cleared: ((Int) -> Void)? = nil) {
        for i in 0..<store.count {
            switch store.slots[i] {
            case .object(let o?) where o === target: store.slots[i] = .nothing; cleared?(i)
            case .record(let r): clearObject(r.fields, target)
            case .array(let a): if let e = a.elements { clearObject(e, target) }
            default: break
            }
        }
    }
}

/// The two exact counts of §17.1 (storage cells and string data) of one instance, checked against its limits. Every failing allocation
/// or write is error 7 and changes nothing (the caller checks before it writes).
package final class StorageAccount {
    package private(set) var cells: Int64 = 0
    package private(set) var stringData: Int64 = 0
    package let limits: ScriptLimits
    private let maxCells: Int64
    private let maxStrings: Int64
    private var closed = false

    init(_ limits: ScriptLimits) { self.limits = limits; maxCells = Int64(limits.maxStorageCells); maxStrings = Int64(limits.maxStringData) }

    /// Allocates cells and the string data of their initial values, or raises error 7.
    func allocate(_ cells: Int64, _ strings: Int64) throws {
        if cells > maxCells - self.cells || strings > maxStrings - stringData { throw ScriptRuntimeError(ScriptErrors.outOfMemory) }
        self.cells += cells; stringData += strings
    }

    /// Checks that the counts can change by the deltas (after a release of the old storage), or raises error 7.
    func check(_ cellDelta: Int64, _ stringDelta: Int64) throws {
        if cellDelta > maxCells - cells || stringDelta > maxStrings - stringData { throw ScriptRuntimeError(ScriptErrors.outOfMemory) }
    }

    func apply(_ cellDelta: Int64, _ stringDelta: Int64) {
        if closed { return }
        cells &+= cellDelta; stringData &+= stringDelta
    }

    func release(_ cells: Int64, _ strings: Int64) {
        if closed { return }
        self.cells &-= cells; stringData &-= strings
    }

    /// Disposal (§17.1 "End, disposal: release everything"): the counts are zero from now on.
    func close() { closed = true; cells = 0; stringData = 0 }
}
