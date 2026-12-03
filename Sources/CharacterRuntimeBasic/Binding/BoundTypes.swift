// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// A static type (CharacterScript.md §6.1): a scalar, an object type (`Character`, `Resource`, a host interface), a record, an array,
/// the type of `Nothing`, or one of the binder's internal types (`ErrorType` after a reported error, `UncheckedType` for unchecked host
/// members, `VoidType` for calls without a value). Compare with `===` for the singletons, `TypeFacts.sameType` for identity of types.
package class BoundType: CustomStringConvertible {
    package var name: String { fatalError("abstract") }
    package var isScalar: Bool { false }
    /// A numeric scalar type.
    package var isNumeric: Bool { false }
    package var isObject: Bool { false }
    /// True for `ErrorType` and `UncheckedType`: no further diagnostics are reported for them.
    package var isLenient: Bool { false }
    /// Storage cells of one value of this type (decision B.6): 1 for scalars and objects, the field cells of a record, the element count
    /// times the element cells of a fixed-size array, 0 for a dynamic array.
    package var cells: Int64 { fatalError("abstract") }
    package var description: String { name }
}

package final class ScalarType: BoundType {
    package let scalar: ScriptScalarType
    private init(_ type: ScriptScalarType) { scalar = type }
    package nonisolated(unsafe) static let byte = ScalarType(.byte), integer = ScalarType(.integer), long = ScalarType(.long), single = ScalarType(.single),
        double = ScalarType(.double), boolean = ScalarType(.boolean), string = ScalarType(.string)
    package static func of(_ type: ScriptScalarType) -> ScalarType {
        switch type {
        case .byte: byte
        case .integer: integer
        case .long: long
        case .single: single
        case .double: double
        case .boolean: boolean
        case .string: string
        }
    }
    package override var isNumeric: Bool { scalar <= .double }
    package var isIntegral: Bool { scalar <= .long }
    package override var name: String { scalar.description }
    package override var isScalar: Bool { true }
    package override var cells: Int64 { 1 }
}

/// The three kinds of object types.
package enum ObjectKind: Sendable, Hashable { case character, resource, host }

/// `Character`, `Resource` or a host interface type (§10.2). A host interface type without a description (validation without an
/// environment) is unchecked: its members are reported as `unchecked-member`.
package final class ObjectType: BoundType {
    package let kind: ObjectKind
    private let typeName: String
    /// The interface description of a host type; nil when unchecked.
    package let interface: ScriptInterfaceDescription?
    private init(_ kind: ObjectKind, _ name: String, _ description: ScriptInterfaceDescription?) { self.kind = kind; typeName = name; interface = description }
    package nonisolated(unsafe) static let character = ObjectType(.character, "Character", nil), resource = ObjectType(.resource, "Resource", nil)
    package static func host(_ name: String, _ description: ScriptInterfaceDescription?) -> ObjectType { ObjectType(.host, description?.name ?? name, description) }
    package override var name: String { typeName }
    package override var isObject: Bool { true }
    package override var cells: Int64 { 1 }
    package func sameAs(_ other: ObjectType) -> Bool { kind == other.kind && (kind != .host || ASCII.equalsIgnoringCase(name, other.name)) }
}

/// The type of the literal `Nothing`: assignable to every object type.
package final class NothingType: BoundType {
    package nonisolated(unsafe) static let instance = NothingType()
    package override var name: String { "Nothing" }
    package override var isObject: Bool { true }
    package override var cells: Int64 { 1 }
}

/// A record type (§5.3): fields in declaration order with their cells.
package final class RecordType: BoundType {
    private let typeName: String
    package let declaration: TypeDeclaration
    /// Position in `BoundProgram.records`.
    package let index: Int
    package private(set) var fields: [RecordField] = []
    /// Computed after all fields are resolved (and recursion has been excluded).
    package var cellCount: Int64 = 0
    package init(_ name: String, _ declaration: TypeDeclaration, _ index: Int) { typeName = name; self.declaration = declaration; self.index = index }
    package override var name: String { typeName }
    package override var cells: Int64 { cellCount }
    package func add(_ field: RecordField) { fields.append(field) }
    package func field(_ name: String) -> RecordField? { fields.first { ASCII.equalsIgnoringCase($0.name, name) } }
}

/// A field of a record: its index (the position in the record's storage) and type (a non-array type or a fixed-size array).
package struct RecordField {
    package let name: String
    package let index: Int
    package let type: BoundType
    package let declaration: FieldDeclarator
    package init(_ name: String, _ index: Int, _ type: BoundType, _ declaration: FieldDeclarator) {
        self.name = name; self.index = index; self.type = type; self.declaration = declaration
    }
}

/// One dimension of a fixed-size array.
package struct ArrayBounds: Sendable, Hashable {
    package let lower: Int32
    package let upper: Int32
    package init(_ lower: Int32, _ upper: Int32) { self.lower = lower; self.upper = upper }
}

/// An array type (§5.2): element type (never an array), rank and bounds. Fixed-size arrays have `isFixed` true and their constant
/// bounds; dynamic arrays have no bounds and an unknown rank; an array parameter (`Name() As T`) has unknown fixedness (`isFixed` nil)
/// because it refers to the caller's array.
package final class ArrayType: BoundType {
    package let element: BoundType
    package let isFixed: Bool?
    package let bounds: [ArrayBounds]?
    package init(_ element: BoundType, _ isFixed: Bool?, _ bounds: [ArrayBounds]?) { self.element = element; self.isFixed = isFixed; self.bounds = bounds }
    /// The rank of a fixed-size array; nil when it is decided at run time.
    package var rank: Int? { bounds?.count }
    /// Elements of a fixed-size array (exact; saturates at `Int64.max`, far above every limit).
    package var elementCount: Int64 {
        guard let bounds else { return 0 }
        var n: Int64 = 1
        for b in bounds {
            let (r, o) = n.multipliedReportingOverflow(by: Int64(b.upper) - Int64(b.lower) + 1)
            n = o ? Int64.max : r
        }
        return n
    }
    package override var name: String { element.name + "()" }
    package override var cells: Int64 {
        guard isFixed == true else { return 0 }
        let (r, o) = elementCount.multipliedReportingOverflow(by: element.cells)
        return o ? Int64.max : r
    }
}

package final class ErrorType: BoundType {
    package nonisolated(unsafe) static let instance = ErrorType()
    package override var name: String { "?" }
    package override var isLenient: Bool { true }
    package override var cells: Int64 { 0 }
}

/// The type of an unchecked host member access (no interface description): any use is accepted, nothing is executable.
package final class UncheckedType: BoundType {
    package nonisolated(unsafe) static let instance = UncheckedType()
    package override var name: String { "unchecked" }
    package override var isLenient: Bool { true }
    package override var cells: Int64 { 1 }
}

/// The "type" of a call that returns no value.
package final class VoidType: BoundType {
    package nonisolated(unsafe) static let instance = VoidType()
    package override var name: String { "no value" }
    package override var cells: Int64 { 0 }
}

extension BoundType {
    package func `is`(_ scalar: ScriptScalarType) -> Bool { (self as? ScalarType)?.scalar == scalar }
    package var scalarOf: ScriptScalarType? { (self as? ScalarType)?.scalar }
}

package enum TypeFacts {
    /// Exact type identity (§7.4 `ByRef`: "exactly the parameter's type").
    package static func sameType(_ a: BoundType, _ b: BoundType) -> Bool {
        switch (a, b) {
        case let (x as ScalarType, y as ScalarType): return x.scalar == y.scalar
        case let (x as ObjectType, y as ObjectType): return x.sameAs(y)
        case let (x as RecordType, y as RecordType): return x === y
        case let (x as ArrayType, y as ArrayType): return sameType(x.element, y.element)
        default: return a.isLenient || b.isLenient
        }
    }

    /// The scalar type named by a type keyword.
    package static func scalarFromKeyword(_ kind: ScriptTokenKind) -> ScalarType? {
        switch kind {
        case .byte: .byte
        case .integer: .integer
        case .long: .long
        case .single: .single
        case .double: .double
        case .boolean: .boolean
        case .string: .string
        default: nil
        }
    }

    /// A scalar type by name (interface descriptions, §10.2), ignoring ASCII case.
    package static func scalarFromName(_ name: String?) -> ScalarType? {
        guard let name, let k = Keywords.lookup(name) else { return nil }
        return scalarFromKeyword(k)
    }
}
