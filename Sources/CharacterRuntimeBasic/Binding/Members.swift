// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

/// Kinds of object members.
package enum MemberKind: Sendable, Hashable {
    /// A method without a value (character request and control methods, host `sub` members).
    case method
    /// A method with a value (host `function` members).
    case function
    /// A property: readable, and writable when `ObjectMember.isWritable`.
    case property
}

/// The members of `Character` (§8.3).
package enum CharacterMember: String, Sendable, Hashable, CaseIterable {
    case show = "Show", hide = "Hide", play = "Play", playState = "PlayState", speak = "Speak", think = "Think", moveTo = "MoveTo"
    case gestureAt = "GestureAt", wait = "Wait", stop = "Stop", stopAll = "StopAll", dismissBalloon = "DismissBalloon"
    case name = "Name", left = "Left", top = "Top", width = "Width", height = "Height", scale = "Scale", visible = "Visible"
    case idleEnabled = "IdleEnabled", soundEffectsEnabled = "SoundEffectsEnabled", speechEnabled = "SpeechEnabled", balloonEnabled = "BalloonEnabled"
}

/// The members of `Resource` (§10.3).
package enum ResourceMember: String, Sendable, Hashable { case name = "Name", mediaType = "MediaType" }

/// A parameter of an object member: by value; `isOptional` with an optional `defaultValue` (an optional parameter without a default is
/// passed as absent: `Speak`'s `Audio` and `Balloon`, `MoveTo`'s `Speed`).
package struct MemberParameter {
    package let name: String
    package let type: BoundType
    package let isOptional: Bool
    package let defaultValue: ScriptValue?
    package init(_ name: String, _ type: BoundType, _ isOptional: Bool, _ defaultValue: ScriptValue? = nil) {
        self.name = name; self.type = type; self.isOptional = isOptional; self.defaultValue = defaultValue
    }
}

/// A member of an object type, by name and descriptor (no runtime types): character members (§8.3) with their classification, resource
/// properties (§10.3) and host interface members (§10.2).
package struct ObjectMember {
    package let owner: ObjectKind
    package let name: String
    package let kind: MemberKind
    package let parameters: [MemberParameter]
    package let valueType: BoundType?
    package var isWritable = false
    /// A character request method: submits one runtime request and is a blocking point (§8.3, §9.2).
    package var isRequest = false
    /// A control method (`Stop`, `StopAll`): needs no lease inside `Parallel` (§9.4).
    package var isControl = false
    package var character: CharacterMember?
    package var resource: ResourceMember?
    /// The host member description (host members only).
    package var host: ScriptInterfaceMember?
    /// The interface name (host members only).
    package var interface: String?

    package init(_ owner: ObjectKind, _ name: String, _ kind: MemberKind, _ parameters: [MemberParameter], _ valueType: BoundType?) {
        self.owner = owner; self.name = name; self.kind = kind; self.parameters = parameters; self.valueType = valueType
    }

    /// A host method call is a blocking point (§9.2) completed by the host.
    package var isHostCall: Bool { owner == .host && kind != .property }
}

/// The fixed member tables of `Character` and `Resource`, and host members from interface descriptions.
package enum MemberCatalog {
    private static func p(_ name: String, _ type: BoundType) -> MemberParameter { MemberParameter(name, type, false) }
    private static func opt(_ name: String, _ type: BoundType, _ value: ScriptValue? = nil) -> MemberParameter { MemberParameter(name, type, true, value) }
    private static let no = ScriptValue.boolean(false)

    private static func request(_ m: CharacterMember, _ ps: MemberParameter...) -> ObjectMember {
        var member = ObjectMember(.character, m.rawValue, .method, ps, nil)
        member.isRequest = true; member.character = m
        return member
    }
    private static func property(_ m: CharacterMember, _ type: BoundType, _ writable: Bool) -> ObjectMember {
        var member = ObjectMember(.character, m.rawValue, .property, [], type)
        member.isWritable = writable; member.character = m
        return member
    }
    private static func control(_ m: CharacterMember, isControl: Bool) -> ObjectMember {
        var member = ObjectMember(.character, m.rawValue, .method, [], nil)
        member.isControl = isControl; member.character = m
        return member
    }

    /// §8.3 in table order.
    package nonisolated(unsafe) static let character: [ObjectMember] = [
        request(.show, opt("Fast", ScalarType.boolean, no)),
        request(.hide, opt("Fast", ScalarType.boolean, no)),
        request(.play, p("Animation", ScalarType.string), opt("Interrupt", ScalarType.boolean, no)),
        request(.playState, p("State", ScalarType.string), opt("Interrupt", ScalarType.boolean, no)),
        request(.speak, p("Text", ScalarType.string), opt("Audio", ObjectType.resource), opt("Balloon", ScalarType.boolean), opt("Interrupt", ScalarType.boolean, no)),
        request(.think, p("Text", ScalarType.string), opt("Interrupt", ScalarType.boolean, no)),
        request(.moveTo, p("X", ScalarType.double), p("Y", ScalarType.double), opt("Speed", ScalarType.double)),
        request(.gestureAt, p("X", ScalarType.double), p("Y", ScalarType.double)),
        request(.wait, p("Milliseconds", ScalarType.long)),
        control(.stop, isControl: true),
        control(.stopAll, isControl: true),
        control(.dismissBalloon, isControl: false),
        property(.name, ScalarType.string, false),
        property(.left, ScalarType.double, true),
        property(.top, ScalarType.double, true),
        property(.width, ScalarType.double, false),
        property(.height, ScalarType.double, false),
        property(.scale, ScalarType.double, true),
        property(.visible, ScalarType.boolean, false),
        property(.idleEnabled, ScalarType.boolean, true),
        property(.soundEffectsEnabled, ScalarType.boolean, true),
        property(.speechEnabled, ScalarType.boolean, true),
        property(.balloonEnabled, ScalarType.boolean, true),
    ]

    package nonisolated(unsafe) static let resource: [ObjectMember] = {
        var name = ObjectMember(.resource, "Name", .property, [], ScalarType.string); name.resource = .name
        var media = ObjectMember(.resource, "MediaType", .property, [], ScalarType.string); media.resource = .mediaType
        return [name, media]
    }()

    /// The character events (§8.3).
    package static let characterEvents = ["Click", "DoubleClick"]

    package static func find(_ type: ObjectType, _ name: String) -> ObjectMember? {
        switch type.kind {
        case .character: return character.first { ASCII.equalsIgnoringCase($0.name, name) }
        case .resource: return resource.first { ASCII.equalsIgnoringCase($0.name, name) }
        case .host:
            guard let description = type.interface, let host = description.member(name) else { return nil }
            let kind: MemberKind = switch host.kind { case .sub: .method; case .function: .function; case .property: .property }
            var member = ObjectMember(.host, host.name, kind,
                                      host.parameters.map { MemberParameter($0.name, ScalarType.of($0.type), $0.defaultValue != nil, $0.defaultValue) },
                                      host.type.map { ScalarType.of($0) })
            member.isWritable = host.isWritable; member.host = host; member.interface = description.name
            return member
        }
    }

    /// The events of an object type with their parameter types; nil when unknown (unchecked host type).
    package static func events(_ type: ObjectType) -> [(name: String, parameters: [ScalarType])]? {
        switch type.kind {
        case .character: return characterEvents.map { ($0, []) }
        case .resource: return []
        case .host:
            guard let description = type.interface else { return nil }
            return description.events.map { e in (e.name, e.parameters.map { ScalarType.of($0.type) }) }
        }
    }
}
