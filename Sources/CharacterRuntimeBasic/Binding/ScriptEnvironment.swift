// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// What validation resolves a script against (CharacterScript.md §10.1, §16.3): characters with their animation and state names,
/// resources, host interface descriptions, host character bindings and host object bindings. A member left nil is *not checked* (its
/// names produce no resolution diagnostics); an empty list means "none exist".
public struct ScriptEnvironment: Sendable {
    /// Characters a script may load with `LoadCharacter` (§8.1).
    public var characters: [ScriptCharacterDescription]?
    /// Resources for `LoadResource` and `LoadResString` (§10.3); several entries may share an id (language variants).
    public var resources: [ScriptResourceDescription]?
    /// Host interface descriptions (§10.2). When nil, host members are reported as unchecked, never as valid.
    public var interfaces: [ScriptInterfaceDescription]?
    /// Names the host binds for `HostCharacter` (§8.1).
    public var hostCharacters: [String]?
    /// Objects the host binds for `HostObject` (§10.2) with their interface names.
    public var hostObjects: [ScriptHostObjectDescription]?

    public init(characters: [ScriptCharacterDescription]? = nil, resources: [ScriptResourceDescription]? = nil,
                interfaces: [ScriptInterfaceDescription]? = nil, hostCharacters: [String]? = nil, hostObjects: [ScriptHostObjectDescription]? = nil) {
        self.characters = characters; self.resources = resources; self.interfaces = interfaces
        self.hostCharacters = hostCharacters; self.hostObjects = hostObjects
    }
}

/// A character known to the validator: its id and the names of its animations and states (matched ignoring case, §8.3).
/// `unavailableAnimations` and `unusableStates` name the ones the character lists but cannot play (`unavailable-animation`,
/// `state-unusable`). Ids are compared exactly; animation and state names ignoring case.
public struct ScriptCharacterDescription: Sendable, Hashable {
    public var id: String
    public var animations: [String]
    public var states: [String]
    public var unavailableAnimations: [String] = []
    public var unusableStates: [String] = []
    /// The character exists but cannot be read (`character-invalid`).
    public var isInvalid = false
    public init(id: String, animations: [String], states: [String], unavailableAnimations: [String] = [], unusableStates: [String] = [], isInvalid: Bool = false) {
        self.id = id; self.animations = animations; self.states = states
        self.unavailableAnimations = unavailableAnimations; self.unusableStates = unusableStates; self.isInvalid = isInvalid
    }
}

/// A resource known to the validator (CharacterPack.md §5.5): id, media type, language (nil: neutral) and declared duration.
public struct ScriptResourceDescription: Sendable, Hashable {
    public var id: String
    public var type: String
    public var language: String?
    public var durationMs: Int?
    public init(id: String, type: String, language: String? = nil, durationMs: Int? = nil) {
        self.id = id; self.type = type; self.language = language; self.durationMs = durationMs
    }
}

/// A host object binding: the `HostObject` name and the interface name of the bound object.
public struct ScriptHostObjectDescription: Sendable, Hashable {
    public var name: String
    public var interface: String
    public init(name: String, interface: String) { self.name = name; self.interface = interface }
}

/// The kinds of host interface members (§10.2).
public enum ScriptInterfaceMemberKind: Sendable, Hashable { case sub, function, property }

/// A parameter of a host member or event: by value always (§7.4 host boundary), scalar, optionally with a default.
public struct ScriptInterfaceParameter: Sendable, Hashable {
    public var name: String
    public var type: ScriptScalarType
    public var defaultValue: ScriptValue?
    public init(name: String, type: ScriptScalarType, defaultValue: ScriptValue? = nil) { self.name = name; self.type = type; self.defaultValue = defaultValue }
}

/// A member of a host interface (§10.2): `type` is the result type of a function or the type of a property; `isWritable` marks a
/// `readwrite` property; `isOptional`: the member may be absent from a host (error 438).
public struct ScriptInterfaceMember: Sendable, Hashable {
    public var name: String
    public var kind: ScriptInterfaceMemberKind
    public var parameters: [ScriptInterfaceParameter]
    public var type: ScriptScalarType?
    public var isWritable: Bool
    public var isOptional: Bool
    public init(name: String, kind: ScriptInterfaceMemberKind, parameters: [ScriptInterfaceParameter], type: ScriptScalarType? = nil,
                isWritable: Bool = false, isOptional: Bool = false) {
        self.name = name; self.kind = kind; self.parameters = parameters; self.type = type; self.isWritable = isWritable; self.isOptional = isOptional
    }
}

/// An event of a host interface (§10.2).
public struct ScriptInterfaceEvent: Sendable, Hashable {
    public var name: String
    public var parameters: [ScriptInterfaceParameter]
    public init(name: String, parameters: [ScriptInterfaceParameter]) { self.name = name; self.parameters = parameters }
}

/// A host interface description (CharacterScript.md §10.2): the interface name (a type name in scripts), its members and events. Created
/// only through `fromJson` or `create`, which refuse invalid descriptions with `interface-invalid` diagnostics (a `ByRef` parameter,
/// more than 16 parameters, a non-scalar type, duplicate names, …).
public final class ScriptInterfaceDescription: Sendable {
    /// Parameters of one member or event (§17, host call arguments).
    public static let maxParameters = 16

    public let name: String
    public let members: [ScriptInterfaceMember]
    public let events: [ScriptInterfaceEvent]

    private init(_ name: String, _ members: [ScriptInterfaceMember], _ events: [ScriptInterfaceEvent]) { self.name = name; self.members = members; self.events = events }

    public func member(_ name: String) -> ScriptInterfaceMember? { members.first { ASCII.equalsIgnoringCase($0.name, name) } }
    public func event(_ name: String) -> ScriptInterfaceEvent? { events.first { ASCII.equalsIgnoringCase($0.name, name) } }

    /// Validates a description built in code; returns nil with `interface-invalid` diagnostics when it is not valid.
    public static func create(name: String, members: [ScriptInterfaceMember], events: [ScriptInterfaceEvent]) -> (description: ScriptInterfaceDescription?, diagnostics: [ScriptDiagnostic]) {
        var problems: [String] = []
        checkName(name, "interface", &problems, isType: true)
        var memberNames = Set<CaseInsensitiveKey>()
        for m in members {
            checkName(m.name, "member '\(m.name)'", &problems, isType: false)
            if !memberNames.insert(CaseInsensitiveKey(m.name)).inserted { problems.append("member '\(m.name)' is declared twice") }
            if m.kind == .property {
                if !m.parameters.isEmpty { problems.append("property '\(m.name)' cannot have parameters") }
                if m.type == nil { problems.append("property '\(m.name)' needs a type") }
            } else {
                if m.kind == .function && m.type == nil { problems.append("function '\(m.name)' needs a result type") }
                if m.kind == .sub && m.type != nil { problems.append("sub '\(m.name)' cannot return a value") }
                if m.isWritable { problems.append("member '\(m.name)' is not a property") }
                checkParameters(m.parameters, "member '\(m.name)'", &problems)
            }
        }
        var eventNames = Set<CaseInsensitiveKey>()
        for e in events {
            checkName(e.name, "event '\(e.name)'", &problems, isType: false)
            if !eventNames.insert(CaseInsensitiveKey(e.name)).inserted { problems.append("event '\(e.name)' is declared twice") }
            checkParameters(e.parameters, "event '\(e.name)'", &problems)
            if e.parameters.contains(where: { $0.defaultValue != nil }) { problems.append("event '\(e.name)' parameters cannot have defaults") }
        }
        let diagnostics = problems.map(invalid)
        return (problems.isEmpty ? ScriptInterfaceDescription(name, members, events) : nil, diagnostics)
    }

    private static func checkParameters(_ parameters: [ScriptInterfaceParameter], _ owner: String, _ problems: inout [String]) {
        if parameters.count > maxParameters { problems.append("\(owner) has \(parameters.count) parameters; at most \(maxParameters) are allowed (CharacterScript.md §17)") }
        var names = Set<CaseInsensitiveKey>()
        var optionalSeen = false
        for p in parameters {
            checkName(p.name, "parameter '\(p.name)' of \(owner)", &problems, isType: false)
            if !names.insert(CaseInsensitiveKey(p.name)).inserted { problems.append("\(owner) declares parameter '\(p.name)' twice") }
            if let d = p.defaultValue, d.type != p.type { problems.append("the default of parameter '\(p.name)' of \(owner) is not a \(p.type)") }
            if optionalSeen && p.defaultValue == nil { problems.append("parameter '\(p.name)' of \(owner) must have a default: it follows an optional parameter") }
            if p.defaultValue != nil { optionalSeen = true }
        }
    }

    private static func isAsciiLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }

    private static func checkName(_ name: String, _ what: String, _ problems: inout [String], isType: Bool) {
        let bytes = Array(name.utf8)
        if bytes.isEmpty || name.utf16.count > 255 || !isAsciiLetter(bytes[0])
            || !bytes.allSatisfy({ isAsciiLetter($0) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F }) {
            problems.append("the name of the \(what) is not an identifier"); return
        }
        if isType && (Keywords.lookup(name) != nil || ASCII.equalsIgnoringCase(name, "Character") || ASCII.equalsIgnoringCase(name, "Resource")) {
            problems.append("'\(name)' cannot name an interface")
        }
    }

    private static func invalid(_ problem: String) -> ScriptDiagnostic {
        ScriptDiagnostic(ScriptDiagnosticCodes.interfaceInvalid, .error, .origin, "Invalid interface description: \(problem) (CharacterScript.md §10.2).")
    }

    /// Reads the JSON shape of §10.2: `{"interface", "members": [{"name", "kind": "sub"|"function"|"property", "optional", "parameters":
    /// [{"name", "type", "default"}], "returns", "type", "access": "read"|"readwrite"}], "events": [{"name", "parameters"}]}`. A parameter
    /// marked `"byRef": true` or `"passing": "ByRef"` is refused; unknown members (other than `"description"`) are refused; a key repeated
    /// in one object is refused.
    public static func fromJson(_ json: String) -> (description: ScriptInterfaceDescription?, diagnostics: [ScriptDiagnostic]) {
        var problems: [String] = []
        do {
            let root = try StrictJson.parse(json)
            let result = read(root, &problems)
            if problems.isEmpty, let result { return create(name: result.name, members: result.members, events: result.events) }
        } catch let failure as StrictJson.Failure {
            problems.append("the text is not JSON: " + failure.description)
        } catch {
            problems.append("the text is not JSON")
        }
        return (nil, problems.map(invalid))
    }

    private static func read(_ root: StrictJson, _ problems: inout [String]) -> (name: String, members: [ScriptInterfaceMember], events: [ScriptInterfaceEvent])? {
        guard case .object = root else { problems.append("the description is not an object"); return nil }
        keys(root, "description", ["interface", "members", "events", "description"], &problems)
        let name = text(root, "interface", "the description", &problems, required: true)
        var members: [ScriptInterfaceMember] = []
        for m in array(root, "members", "the description", &problems) {
            guard case .object = m else { problems.append("a member is not an object"); continue }
            let memberName = text(m, "name", "a member", &problems, required: true) ?? ""
            let owner = "member '\(memberName)'"
            keys(m, owner, ["name", "kind", "optional", "parameters", "returns", "type", "access", "description"], &problems)
            let kindText = text(m, "kind", owner, &problems, required: true)
            let kind: ScriptInterfaceMemberKind? = switch kindText { case "sub": .sub; case "function": .function; case "property": .property; default: nil }
            guard let kind else {
                if let kindText { problems.append("\(owner) has kind '\(kindText)'; expected sub, function or property") }
                continue
            }
            let optional = flag(m, "optional", owner, &problems)
            let parameters = self.parameters(m, owner, &problems, allowDefaults: true)
            var type: ScriptScalarType?
            var writable = false
            if kind == .function { type = typeOf(m, "returns", owner, &problems, required: true) }
            else if m["returns"] != nil { problems.append("\(owner) is not a function and cannot have 'returns'") }
            if kind == .property {
                type = typeOf(m, "type", owner, &problems, required: true)
                let access = text(m, "access", owner, &problems, required: false) ?? "read"
                if access != "read" && access != "readwrite" { problems.append("\(owner) has access '\(access)'; expected read or readwrite") }
                writable = access == "readwrite"
                if m["parameters"] != nil { problems.append("property '\(memberName)' cannot have parameters") }
            } else {
                if m["type"] != nil { problems.append("\(owner) is not a property and cannot have 'type'") }
                if m["access"] != nil { problems.append("\(owner) is not a property and cannot have 'access'") }
            }
            members.append(ScriptInterfaceMember(name: memberName, kind: kind, parameters: parameters, type: type, isWritable: writable, isOptional: optional))
        }
        var events: [ScriptInterfaceEvent] = []
        for e in array(root, "events", "the description", &problems) {
            guard case .object = e else { problems.append("an event is not an object"); continue }
            let eventName = text(e, "name", "an event", &problems, required: true) ?? ""
            keys(e, "event '\(eventName)'", ["name", "parameters", "description"], &problems)
            events.append(ScriptInterfaceEvent(name: eventName, parameters: parameters(e, "event '\(eventName)'", &problems, allowDefaults: false)))
        }
        guard let name else { return nil }
        return (name, members, events)
    }

    private static func parameters(_ owner: StrictJson, _ what: String, _ problems: inout [String], allowDefaults: Bool) -> [ScriptInterfaceParameter] {
        var result: [ScriptInterfaceParameter] = []
        for p in array(owner, "parameters", what, &problems) {
            guard case .object = p else { problems.append("a parameter of \(what) is not an object"); continue }
            let name = text(p, "name", "a parameter of \(what)", &problems, required: true) ?? ""
            let label = "parameter '\(name)' of \(what)"
            keys(p, label, ["name", "type", "default", "byRef", "passing", "description"], &problems)
            if case .bool(true)? = p["byRef"] { problems.append("\(label) is ByRef; host members and events take values only (CharacterScript.md §7.4)") }
            if let passing = p["passing"] {
                var byVal = false
                if case .string(let s) = passing { byVal = ASCII.equalsIgnoringCase(s, "ByVal") }
                if !byVal { problems.append("\(label) is not passed ByVal; host members and events take values only (CharacterScript.md §7.4)") }
            }
            let type = typeOf(p, "type", label, &problems, required: true)
            var defaultValue: ScriptValue?
            if let d = p["default"] {
                if !allowDefaults { problems.append("\(label) cannot have a default") }
                else if let type { defaultValue = self.defaultValue(d, type, label, &problems) }
            }
            if let type { result.append(ScriptInterfaceParameter(name: name, type: type, defaultValue: defaultValue)) }
        }
        return result
    }

    private static func defaultValue(_ value: StrictJson, _ type: ScriptScalarType, _ label: String, _ problems: inout [String]) -> ScriptValue? {
        switch (type, value) {
        case (.string, .string(let s)): return .string(s)
        case (.boolean, .bool(let b)): return .boolean(b)
        case (_, .number(let raw)) where type.isNumeric:
            var source: ScriptValue?
            if let i = int32(raw) { source = .long(i) } else if let d = Double(raw) { source = .double(d) }
            if let source, let converted = try? ScriptConversions.toNumeric(source, type) { return converted }
        default: break
        }
        problems.append("the default of \(label) is not a valid \(type) value")
        return nil
    }

    /// `JsonElement.TryGetInt32`: an integer spelling (no fraction or exponent) in the Int32 range.
    private static func int32(_ raw: String) -> Int32? {
        guard !raw.utf8.contains(where: { $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") }) else { return nil }
        return Int32(raw)
    }

    private static func keys(_ element: StrictJson, _ what: String, _ allowed: [String], _ problems: inout [String]) {
        guard case .object(let members) = element else { return }
        for (key, _) in members where !allowed.contains(where: { ASCII.exactEquals($0, key) }) {
            problems.append("\(what) has the unknown member '\(key)'")
        }
    }

    private static func text(_ element: StrictJson, _ key: String, _ what: String, _ problems: inout [String], required: Bool) -> String? {
        guard let value = element[key] else { if required { problems.append("\(what) has no '\(key)'") }; return nil }
        guard case .string(let s) = value else { problems.append("'\(key)' of \(what) is not a string"); return nil }
        return s
    }

    private static func flag(_ element: StrictJson, _ key: String, _ what: String, _ problems: inout [String]) -> Bool {
        guard let value = element[key] else { return false }
        if case .bool(let b) = value { return b }
        problems.append("'\(key)' of \(what) is not a boolean")
        return false
    }

    private static func array(_ element: StrictJson, _ key: String, _ what: String, _ problems: inout [String]) -> [StrictJson] {
        guard let value = element[key] else { return [] }
        guard case .array(let items) = value else { problems.append("'\(key)' of \(what) is not a list"); return [] }
        return items
    }

    private static func typeOf(_ element: StrictJson, _ key: String, _ what: String, _ problems: inout [String], required: Bool) -> ScriptScalarType? {
        guard let name = text(element, key, what, &problems, required: required) else { return nil }
        if let scalar = TypeFacts.scalarFromName(name) { return scalar.scalar }
        problems.append("'\(key)' of \(what) is '\(name)'; host members use the scalar types Byte, Integer, Long, Single, Double, Boolean and String (CharacterScript.md §10.2)")
        return nil
    }
}
