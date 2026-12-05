// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Dispatch
import Foundation
import Testing
import CharacterRuntimeScript

/// The semantic model of CharacterScript.md §16.7 on the public SDK (the conformance group S17 covers the canonical results).
@Suite("Binding: semantic model") struct SemanticModelTests {
    static func analyze(_ text: String, _ environment: ScriptEnvironment? = nil) -> ScriptSemanticModel {
        let parsed = CharacterScript.parse(text)
        guard let tree = parsed.tree else { fatalError("no tree: \(parsed.diagnostics)") }
        return CharacterScript.analyze(tree, environment: environment)
    }

    /// The UTF-16 offset of the first occurrence of a marker, plus `delta`.
    static func at(_ model: ScriptSemanticModel, _ marker: String, _ delta: Int = 0, occurrence: Int = 1) -> Int {
        let text = Array(model.tree.text.utf16), m = Array(marker.utf16)
        var seen = 0
        if text.count >= m.count {
            for i in 0...(text.count - m.count) where Array(text[i..<(i + m.count)]) == m {
                seen += 1
                if seen == occurrence { return i + delta }
            }
        }
        Issue.record("marker not found: \(marker)")
        return 0
    }

    static let sample = """
        Version 1.0
        Dim Owl As Character
        Dim Count As Long
        Public Sub Main()
            Dim Local1 As String
            Set Owl = LoadCharacter("owl")
            count = Twice(3)
            Owl.Speak Mid$("abc", 2), Balloon:=True
        End Sub
        Private Function Twice(ByVal V As Long) As Long
            Twice = V * 2
        End Function
        """

    // ───────────────────────────── symbols and built-ins ─────────────────────────────

    @Test func symbolsAreTheDeclarationsInTextOrder() {
        let model = Self.analyze(Self.sample)
        #expect(model.isComplete)
        #expect(model.symbols.map(\.name) == ["Owl", "Count", "Main", "Local1", "Twice", "V"])
        #expect(model.symbols.map(\.kind) == [.moduleVariable, .moduleVariable, .sub, .local, .function, .parameter])
        let main = model.symbols[2]
        #expect(main.access == "Public" && main.isEntry == true && main.type == nil && main.container == nil && main.parameters == [])
        #expect(main.declaration?.startLine == 4 && main.declaration?.startColumn == 12)
        let twice = model.symbols[4]
        #expect(twice.access == "Private" && twice.isEntry == false && twice.type == "Long")
        #expect(twice.parameters == [ScriptSymbolParameter(name: "V", type: "Long", passing: .byVal, isOptional: false, defaultValue: nil)])
        #expect(twice.signature == "Function Twice(ByVal V As Long) As Long")
        #expect(twice.description == twice.signature)
        let local = model.symbols[3]
        #expect(local.container == "Main" && local.type == "String" && local.isEntry == nil && local.access == nil)
        #expect(model.symbols[5].container == "Twice")
        #expect(model.symbols[0].isWithEvents == false && model.symbols[0].type == "Character" && model.symbols[0].bounds == nil)
    }

    @Test func declarationsOfEveryKind() {
        let model = Self.analyze("""
            Version 1.0
            Const Greeting As String = "Hi ""you"" !"
            Private Type Point
                X As Long
                Y(1 To 3) As Double
            End Type
            Dim Corners(1 To 4, 0 To 1) As Point
            Dim Items() As Long
            Event Done(ByVal Score As Long, ByVal Name As String)
            Public Sub Main(Optional ByVal N As Integer = 7)
                Static Seen As Boolean
                Const Limit As Integer = 3
                Dim I As Long
                On Error GoTo Failed
                For I = 1 To Limit
                Next
                Exit Sub
            Failed:
                Resume Next
            End Sub
            Private Sub Fill(A() As Long, ByRef B As Point)
            End Sub
            """)
        let byName = Dictionary(uniqueKeysWithValues: model.symbols.map { ($0.name, $0) })
        #expect(model.symbols.map(\.name) == ["Greeting", "Point", "X", "Y", "Corners", "Items", "Done", "Main", "N", "Seen", "Limit", "I", "Failed", "Fill", "A", "B"])
        #expect(byName["Greeting"]?.kind == .constant && byName["Greeting"]?.value == .string("Hi \"you\" !") && byName["Greeting"]?.type == "String")
        #expect(byName["Greeting"]?.signature == "Const Greeting As String = \"Hi \"\"you\"\" !\"")
        #expect(byName["Point"]?.kind == .record && byName["Point"]?.type == nil && byName["Point"]?.signature == "Type Point")
        #expect(byName["X"]?.kind == .field && byName["X"]?.container == "Point" && byName["X"]?.type == "Long")
        #expect(byName["Y"]?.bounds == [ScriptArrayBound(lower: 1, upper: 3)] && byName["Y"]?.type == "Double()")
        #expect(byName["Corners"]?.bounds == [ScriptArrayBound(lower: 1, upper: 4), ScriptArrayBound(lower: 0, upper: 1)])
        #expect(byName["Corners"]?.type == "Point()")
        #expect(byName["Items"]?.bounds == nil && byName["Items"]?.type == "Long()")
        #expect(byName["Done"]?.kind == .event && byName["Done"]?.parameters?.map(\.type) == ["Long", "String"])
        #expect(byName["Done"]?.parameters?.allSatisfy { $0.passing == .byVal } == true)
        #expect(byName["N"]?.kind == .parameter && byName["Main"]?.parameters?.first?.defaultValue == .integer(7))
        #expect(byName["Main"]?.signature == "Sub Main(Optional ByVal N As Integer = 7)")
        #expect(byName["Seen"]?.kind == .static && byName["Limit"]?.kind == .constant && byName["Limit"]?.container == "Main")
        #expect(byName["Limit"]?.value == .integer(3))
        #expect(byName["I"]?.kind == .local && byName["Failed"]?.kind == .label && byName["Failed"]?.container == "Main")
        #expect(byName["Fill"]?.parameters?.map(\.passing) == [.array, .byRef])
        #expect(byName["Fill"]?.parameters?.first?.type == "Long()")
        #expect(byName["Fill"]?.signature == "Sub Fill(A() As Long, ByRef B As Point)")
        // references: a For variable, a label after GoTo, a record type name
        #expect(model.symbol(at: Self.at(model, "For I") + 4)?.kind == .local)
        #expect(model.symbol(at: Self.at(model, "GoTo Failed") + 5)?.kind == .label)
        #expect(model.symbol(at: Self.at(model, "As Point") + 3)?.kind == .record)
        #expect(model.symbol(at: Self.at(model, "To Limit") + 3)?.name == "Limit")
    }

    @Test func builtinsFollowTheSpecificationOrder() {
        let builtins = ScriptSemanticModel.builtins
        #expect(builtins.count == 47 + 1 + 4 + 1 + 9)
        #expect(builtins.prefix(3).map(\.name) == ["Len", "Left$", "Right$"])
        #expect(builtins.filter { $0.kind == .builtinType }.map(\.name) == ["Byte", "Integer", "Long", "Single", "Double", "Boolean", "String", "Character", "Resource"])
        #expect(builtins.filter { $0.kind == .builtinConstant }.map(\.name) == ["Pi", "vbCrLf", "vbLf", "vbTab"])
        #expect(builtins.filter { $0.kind == .builtinSub }.map(\.name) == ["Randomize"])
        #expect(builtins.filter { $0.kind == .builtinObject }.map(\.name) == ["Err"])
        let inStr = builtins.first { $0.name == "InStr" }!
        #expect(inStr.parameters?.first == ScriptSymbolParameter(name: "start", type: "Long", passing: nil, isOptional: true, defaultValue: .long(1)))
        #expect(inStr.signature == "Function InStr(Optional start As Long = 1, s As String, find As String) As Long")
        #expect(builtins.first { $0.name == "HostObject" }?.type == nil)
        #expect(builtins.allSatisfy { $0.declaration == nil && $0.container == nil })
        // the same list from every model
        #expect(ScriptSemanticModel.builtins.map(\.name) == builtins.map(\.name))
    }

    @Test func builtinNamesResolveWithOrWithoutDollarAndIgnoringCase() {
        let model = Self.analyze("""
            Version 1.0
            Dim Owl As Character
            Dim R As Resource
            Public Sub Main()
                Dim S As String
                S = mid$("abc", 1) & Mid("abc", 2) & UCASE("x") & vbCrLf
                S = CStr(Pi)
                Randomize 3
                Err.Clear
                S = err.Description
            End Sub
            """)
        #expect(model.symbol(at: Self.at(model, "mid$"))?.name == "Mid$")
        #expect(model.symbol(at: Self.at(model, "Mid(\"abc\""))?.name == "Mid$")
        #expect(model.symbol(at: Self.at(model, "UCASE"))?.name == "UCase$")
        #expect(model.symbol(at: Self.at(model, "vbCrLf"))?.kind == .builtinConstant)
        #expect(model.symbol(at: Self.at(model, "Pi)"))?.kind == .builtinConstant)
        #expect(model.symbol(at: Self.at(model, "Randomize"))?.kind == .builtinSub)
        #expect(model.symbol(at: Self.at(model, "Err.Clear"))?.kind == .builtinObject)
        #expect(model.symbol(at: Self.at(model, "Err.Clear", 4))?.kind == .method)
        #expect(model.symbol(at: Self.at(model, "err.Description", 4))?.name == "Description")
        #expect(model.symbol(at: Self.at(model, "As Character", 3))?.kind == .builtinType)
        #expect(model.symbol(at: Self.at(model, "As Resource", 3))?.name == "Resource")
    }

    // ───────────────────────────── scopes and visibility ─────────────────────────────

    @Test func scopesAreProceduresFromFirstTokenToTheirEndLine() {
        let model = Self.analyze(Self.sample)
        #expect(model.scope(at: Self.at(model, "Dim Count")) == nil)
        #expect(model.scope(at: Self.at(model, "Public Sub Main"))?.name == "Main")
        #expect(model.scope(at: Self.at(model, "Dim Local1"))?.name == "Main")
        #expect(model.scope(at: Self.at(model, "End Sub", 7))?.name == "Main")
        #expect(model.scope(at: Self.at(model, "Twice = V"))?.name == "Twice")
        #expect(model.scope(at: model.tree.text.utf16.count) === model.scope(at: Self.at(model, "End Function", 12)))
        #expect(model.scope(at: 0) == nil)
    }

    @Test func visibleSymbolsAreLocalsThenModuleSymbols() {
        let model = Self.analyze(Self.sample)
        #expect(model.visibleSymbols(at: Self.at(model, "count = ")).map(\.name) == ["Local1", "Owl", "Count", "Main", "Twice"])
        #expect(model.visibleSymbols(at: Self.at(model, "Twice = V")).map(\.name) == ["V", "Owl", "Count", "Main", "Twice"])
        #expect(model.visibleSymbols(at: 0).map(\.name) == ["Owl", "Count", "Main", "Twice"])
        // no block scope: a local declared later in the procedure is visible everywhere in it
        let late = Self.analyze("Version 1.0\nPublic Sub Main()\n    If True Then\n        Dim Inner As Long\n    End If\nEnd Sub\n")
        #expect(late.visibleSymbols(at: Self.at(late, "If True")).map(\.name) == ["Inner", "Main"])
    }

    @Test func rejectedDeclarationsAreNotSymbolsAndReferencesUseTheAcceptedOne() {
        let model = Self.analyze("""
            Version 1.0
            Dim Total As Long
            Dim Total As Integer
            Public Sub Main()
                Dim Total As Long
                Dim Count As Long
                Dim Count As String
                Count = Missing + Total
            End Sub
            """)
        #expect(model.symbols.map(\.name) == ["Total", "Main", "Count"])
        #expect(model.symbols[0].type == "Long" && model.symbols[2].type == "Long")
        #expect(model.symbol(at: Self.at(model, "Dim Total As Integer", 4)) == nil)
        #expect(model.symbol(at: Self.at(model, "    Dim Total", 8)) == nil)
        #expect(model.symbol(at: Self.at(model, "Missing")) == nil)
        let total = model.symbol(at: Self.at(model, "+ Total", 2))
        #expect(total === model.symbols[0])
        #expect(model.visibleSymbols(at: Self.at(model, "Count =")).map(\.name) == ["Count", "Total", "Main"])
        let codes = Set(model.diagnostics.map(\.code))
        #expect(codes.isSuperset(of: ["duplicate-declaration", "shadowed-name", "unknown-name"]))
    }

    @Test func namesAreComparedIgnoringCase() {
        let model = Self.analyze(Self.sample)
        let count = model.symbol(at: Self.at(model, "count = "))
        #expect(count?.name == "Count" && count?.kind == .moduleVariable)
        #expect(model.symbol(at: Self.at(model, "Twice(3)"))?.name == "Twice")
        #expect(model.symbol(at: Self.at(model, "Speak"))?.name == "Speak")
        #expect(model.members(of: "character")?.count == model.members(of: "CHARACTER")?.count)
        #expect(model.members(of: "err")?.map(\.name) == ["Number", "Description", "Source", "Clear", "Raise"])
    }

    @Test func symbolAtFindsTheContainingIdentifierElseTheOneEndingThere() {
        let model = Self.analyze(Self.sample)
        let start = Self.at(model, "count = ")
        #expect(model.symbol(at: start)?.name == "Count")
        #expect(model.symbol(at: start + 4)?.name == "Count")
        #expect(model.symbol(at: start + 5)?.name == "Count")     // the identifier ending at p
        #expect(model.symbol(at: start + 6) == nil)                 // between tokens
        // a declared name gives its own symbol
        #expect(model.symbol(at: Self.at(model, "Local1"))?.kind == .local)
        #expect(model.symbol(at: Self.at(model, "Version")) == nil)
    }

    // ───────────────────────────── members ─────────────────────────────

    @Test func membersOfRecordsCharacterResourceAndErr() {
        let model = Self.analyze("Version 1.0\nType Point\n    X As Long\n    Y As Long\nEnd Type\nPublic Sub Main()\n    Dim P As Point\n    P.y = 1\nEnd Sub\n")
        #expect(model.members(of: "point")?.map(\.name) == ["X", "Y"])
        #expect(model.members(of: "Point")?.allSatisfy { $0.kind == .field && $0.container == "Point" } == true)
        #expect(model.symbol(at: Self.at(model, "P.y", 2)) === model.members(of: "Point")?[1])
        let character = model.members(of: "Character")!
        #expect(character.prefix(3).map(\.name) == ["Show", "Hide", "Play"])
        #expect(character.suffix(2).map(\.name) == ["Click", "DoubleClick"])
        #expect(character.suffix(2).allSatisfy { $0.kind == .event && $0.parameters == [] })
        let speak = character.first { $0.name == "Speak" }!
        #expect(speak.kind == .method && speak.isRequest == true && speak.isWritable == nil && speak.container == "Character")
        #expect(speak.parameters?.map(\.name) == ["Text", "Audio", "Balloon", "Interrupt"])
        #expect(speak.parameters?.allSatisfy { $0.passing == nil } == true)
        let stop = character.first { $0.name == "Stop" }!
        #expect(stop.isRequest == false)
        let left = character.first { $0.name == "Left" }!
        #expect(left.kind == .property && left.isWritable == true && left.type == "Double" && left.parameters == nil && left.isRequest == nil)
        #expect(character.first { $0.name == "Width" }?.isWritable == false)
        #expect(model.members(of: "Resource")?.map(\.name) == ["Name", "MediaType"])
        let raise = model.members(of: "Err")!.last!
        #expect(raise.signature == "Err.Raise(number As Long, Optional source As String, Optional description As String)")
        #expect(model.members(of: "Err")!.first!.isWritable == false)
        #expect(model.members(of: "Unknown") == nil)
        #expect(model.members(of: "Long") == nil)
        #expect(model.members(of: "Point()") == nil)
    }

    @Test func describedInterfacesHaveMembersThenEventsAndUndescribedOnesNone() {
        let environment = ScriptEnvironment(interfaces: [BT.codeEditor])
        let source = """
            Version 1.0
            Dim WithEvents Editor As CodeEditor
            Public Sub Main()
                Editor.ShowHint "x", 3
                Wait For Editor.LineChanged(N)
            End Sub
            Private Sub Editor_RunFinished(ByVal Success As Boolean)
            End Sub
            Dim N As Long
            """
        let model = Self.analyze(source, environment)
        let members = model.members(of: "codeeditor")!
        #expect(members.map(\.name) == ["HighlightLine", "ShowHint", "LineCount", "CurrentLine", "ReadOnly", "RunFinished", "LineChanged", "TextChanged"])
        #expect(members.map(\.kind) == [.method, .method, .function, .property, .property, .event, .event, .event])
        #expect(members[1].parameters?.last == ScriptSymbolParameter(name: "Seconds", type: "Integer", passing: nil, isOptional: true, defaultValue: .integer(5)))
        #expect(members[2].type == "Long" && members[2].isRequest == nil && members[3].isWritable == false && members[4].isWritable == true)
        #expect(members[0].isRequest == false)
        #expect(members[6].parameters?.map(\.type) == ["Long"])
        #expect(model.symbol(at: Self.at(model, "ShowHint")) === members[1])
        #expect(model.symbol(at: Self.at(model, "LineChanged")) === members[6])
        #expect(model.symbol(at: Self.at(model, "Wait For Editor", 9))?.isWithEvents == true)
        #expect(model.symbol(at: Self.at(model, "(N)", 1))?.name == "N")
        let handler = model.symbols.first { $0.name == "Editor_RunFinished" }!
        #expect(handler.handler == "Editor.RunFinished" && handler.isEntry == false)

        // without descriptions the interface is unchecked: no member list, members unresolved
        let unchecked = Self.analyze(source)
        #expect(unchecked.members(of: "CodeEditor") == nil)
        #expect(unchecked.symbol(at: Self.at(unchecked, "ShowHint")) == nil)
        #expect(unchecked.symbols.first { $0.name == "Editor" }?.type == "CodeEditor")
        #expect(unchecked.diagnostics.contains { $0.code == "unchecked-member" })
    }

    @Test func undescribedInterfacesHaveNoMembers() {
        let model = Self.analyze("Version 1.0\nDim Ed As Editor\nPublic Sub Main()\nEnd Sub\n")
        #expect(model.members(of: "Editor") == nil)
        #expect(model.members(of: "character") != nil)
        #expect(model.symbols.first { $0.name == "Ed" }?.type == "Editor")
    }

    @Test func hostEnvironmentSymbols() {
        let model = Self.analyze(
            "Version 1.0\nDim Ed As CodeEditor\nDim Guide As Character\nPublic Sub Main()\n    Set Ed = HostObject(\"editor\")\n    Set Guide = HostCharacter(\"guide\")\n    Ed.ReadOnly = True\n    Guide.Left = Ed.LineCount()\nEnd Sub\n",
            BT.exampleEnvironment)
        #expect(model.diagnostics.filter(\.isError).isEmpty)
        #expect(model.symbol(at: Self.at(model, "HostObject"))?.kind == .builtinFunction)
        #expect(model.symbol(at: Self.at(model, "HostCharacter"))?.type == "Character")
        #expect(model.symbol(at: Self.at(model, "ReadOnly"))?.isWritable == true)
        #expect(model.symbol(at: Self.at(model, "Guide.Left", 6))?.container == "Character")
        #expect(model.symbol(at: Self.at(model, "LineCount"))?.kind == .function)
        #expect(model.signature(at: Self.at(model, "LineCount()", 10))?.callee.name == "LineCount")
    }

    // ───────────────────────────── signatures ─────────────────────────────

    @Test func signaturesFindTheInnermostCallAndNamedArgumentsCountAsArguments() {
        let model = Self.analyze(Self.sample)
        let inner = model.signature(at: Self.at(model, "\"abc\""))!
        #expect(inner.callee.name == "Mid$" && inner.argumentIndex == 0)
        #expect(model.signature(at: Self.at(model, "2), Balloon"))?.argumentIndex == 1)
        let named = model.signature(at: Self.at(model, "Balloon:="))!
        #expect(named.callee.name == "Speak" && named.argumentIndex == 1)
        #expect(model.symbol(at: Self.at(model, "Twice(3)"))?.signature == "Function Twice(ByVal V As Long) As Long")
        #expect(model.signature(at: Self.at(model, "3)"))?.callee.name == "Twice")
        #expect(model.signature(at: Self.at(model, "Dim Local1")) == nil)
        #expect(model.signature(at: Self.at(model, "Twice(3)")) == nil)   // the callee name is not in the list
    }

    @Test func signaturesOfProceduresEventsCallsAndBuiltins() {
        let model = Self.analyze("""
            Version 1.0
            Event Moved(ByVal X As Long, ByVal Y As Long)
            Dim A(1 To 3) As Long
            Public Sub Main()
                RaiseEvent Moved(1, 2)
                Call Report(1, 2, 3)
                Report 1, 2, 3
                A(2) = InStr(1, "ab", "b")
            End Sub
            Private Sub Report(ByVal P As Long, ByVal Q As Long, ByVal R As Long)
            End Sub
            """)
        let raise = model.signature(at: Self.at(model, "2)"))!
        #expect(raise.callee.kind == .event && raise.argumentIndex == 1)
        #expect(raise.callee.signature == "Event Moved(ByVal X As Long, ByVal Y As Long)")
        let call = model.signature(at: Self.at(model, "(1, 2, 3)", 7))!
        #expect(call.callee.name == "Report" && call.argumentIndex == 2)
        let statement = model.signature(at: Self.at(model, "Report 1", 7))!
        #expect(statement.callee.name == "Report" && statement.argumentIndex == 0)
        #expect(model.signature(at: Self.at(model, "Report 1, 2, 3") + 14)?.argumentIndex == 2)   // at the end of the statement
        let builtin = model.signature(at: Self.at(model, "\"b\")"))!
        #expect(builtin.callee.name == "InStr" && builtin.argumentIndex == 2)
        // an array index is not a call
        #expect(model.signature(at: Self.at(model, "A(2)", 2)) == nil)
    }

    // ───────────────────────────── positions ─────────────────────────────

    @Test func positionsAreUtf16WithCrLfAndSupplementaryCharacters() {
        let source = "Version 1.0\r\nDim Total As Long\r\nPublic Sub Main()\r\n    total = Len(\"😀\") + Total\r\nEnd Sub\r\n"
        let model = Self.analyze(source)
        // line 4 starts after three CR LF line ends
        let lineStart = model.offset(line: 4, column: 1)
        #expect(lineStart == "Version 1.0\r\nDim Total As Long\r\nPublic Sub Main()\r\n".utf16.count)
        #expect(model.symbol(at: model.offset(line: 4, column: 5))?.name == "Total")
        // `+ Total` after the emoji: the emoji counts two code units, so `Total` starts at column 25 (24 when counting scalars)
        #expect(model.symbol(at: model.offset(line: 4, column: 25))?.kind == .moduleVariable)
        #expect(model.symbol(at: model.offset(line: 4, column: 24)) == nil)
        #expect(model.symbol(at: model.offset(line: 4, column: 30))?.kind == .moduleVariable)   // the identifier ending there
        #expect(model.symbol(at: model.offset(line: 4, column: 13))?.name == "Len")
        #expect(model.symbols.first?.declaration?.startLine == 2 && model.symbols.first?.declaration?.startColumn == 5)
        // offsets are clamped to the text
        #expect(model.offset(line: 99, column: 1) == source.utf16.count)
        #expect(model.offset(line: 1, column: -5) == 0)
        #expect(model.offset(line: 2, column: 1) == 13)
        // an LF-only line end works the same way
        let lf = Self.analyze(source.replacingCRLF())
        #expect(lf.symbol(at: lf.offset(line: 4, column: 25))?.kind == .moduleVariable)
    }

    // ───────────────────────────── invalid and incomplete source ─────────────────────────────

    @Test func incompleteTreesGiveOnlyTheParsedLines() {
        let model = Self.analyze("""
            Version 1.0
            Dim Owl As Character
            Public Sub Main()
                Dim Count As Long
                Count = 1
                Owl.
                Count = Count +
            End Sub
            Private Sub Helper(ByVal N As Long)
                Helper N
            End Sub
            """)
        #expect(!model.isComplete)
        #expect(model.symbols.map(\.name) == ["Owl", "Main", "Count", "Helper", "N"])
        #expect(model.symbol(at: Self.at(model, "Count = 1"))?.name == "Count")
        #expect(model.symbol(at: Self.at(model, "Helper N", 7))?.kind == .parameter)
        #expect(model.symbol(at: Self.at(model, "    Owl.", 4)) == nil)       // the invalid statement contributes nothing
        #expect(model.diagnostics == model.tree.diagnostics)
        #expect(model.diagnostics.contains { $0.isError })
    }

    @Test func aModelBelongsToItsTreeAndAnEditedTextNeedsANewOne() {
        let first = Self.analyze(Self.sample)
        let second = Self.analyze(Self.sample.replacingFirst("Dim Count As Long", "Dim Total As Long"))
        #expect(first.symbols.contains { $0.name == "Count" })
        #expect(!second.symbols.contains { $0.name == "Count" })
        // the old model still describes its own snapshot
        #expect(first.symbol(at: Self.at(first, "count = "))?.name == "Count")
        #expect(second.symbol(at: Self.at(second, "count = ")) == nil)
        #expect(first.isComplete && second.isComplete)
        #expect(second.diagnostics.contains { $0.code == "unknown-name" })
    }

    // ───────────────────────────── agreement with validate ─────────────────────────────

    @Test(arguments: [
        sample,
        "Version 1.0\nDim A As Long\nDim A As Long\nPublic Sub Main()\nX = 1\nEnd Sub\n",
        "Version 1.0\nDim Ed As CodeEditor\nPublic Sub Main()\nEd.Nope 1\nSet Ed = HostObject(\"other\")\nEnd Sub\n",
        "Version 1.0\nPublic Sub Main()\nDim Owl As Character\nSet Owl = LoadCharacter(\"nobody\")\nOwl.Play \"Fly\"\nEnd Sub\n",
        "Version 1.0\nPublic Sub Main(\n",
        "Version 1.0\nType T\nX As T\nEnd Type\nConst C As Long = C + 1\n",
        "Version 1.0\nType T\nX As Long\nEnd Type\nDim Owl As Character\nPublic Sub Main()\nDim V As T\nOn Error GoTo L\nV.X = Err.Number\nOwl.Left = 1\nErr.Raise 5\nL:\nResume Next\nEnd Sub\n",
        "Version 1.0\nDim WithEvents Owl As Character\nPublic Sub Main()\nDim N As Long\nWait For Owl.Click(N)\nFor N = 1 To 2\nNext N\nX = Character\nEnd Sub\n",
    ])
    func diagnosticsAgreeWithValidate(_ source: String) {
        let tree = CharacterScript.parse(source).tree!
        for environment in [nil, BT.exampleEnvironment] {
            let before = CharacterScript.validate(tree, environment: environment)
            let model = CharacterScript.analyze(tree, environment: environment)
            #expect(model.diagnostics == before)
            // analysing changes nothing for later validation, and queries give the same answers every time
            #expect(CharacterScript.validate(tree, environment: environment) == before)
            let offsets = Array(0...tree.text.utf16.count)
            let names = offsets.map { model.symbol(at: $0)?.name }
            #expect(offsets.map { model.symbol(at: $0)?.name } == names)
            #expect(CharacterScript.analyze(tree, environment: environment).symbols.map(\.name) == model.symbols.map(\.name))
        }
    }

    // ───────────────────────────── review regressions ─────────────────────────────

    @Test func typeNamesAsValuesAndUnknownDollarNamesHaveNoSymbol() {
        let model = Self.analyze("Version 1.0\nPublic Sub Main()\n    Dim X As Long\n    X = Character\n    X = Resource + Len(\"a\")\nEnd Sub\n")
        #expect(model.diagnostics.filter { $0.code == "unknown-name" }.count == 2)
        #expect(model.symbol(at: Self.at(model, "Character")) == nil)
        #expect(model.symbol(at: Self.at(model, "Resource")) == nil)
        #expect(model.symbol(at: Self.at(model, "Len"))?.name == "Len")
        // only the spelled $ functions take a $: Len$ is a type-suffix error, not Len
        let suffixed = Self.analyze("Version 1.0\nPublic Sub Main()\n    Dim X As Long\n    X = Len$(\"a\") + Len(\"b\")\nEnd Sub\n")
        #expect(!suffixed.isComplete)
        #expect(suffixed.symbol(at: Self.at(suffixed, "Len$")) == nil)
        #expect(suffixed.symbol(at: Self.at(suffixed, "Len(\"b"))?.name == "Len")
        #expect(suffixed.diagnostics.contains { $0.code == "type-suffix" })
    }

    @Test func aLabelRejectedByTheScopeCheckHasNoSymbolAtTheReference() {
        let model = Self.analyze("Version 1.0\nPublic Sub Main()\n    On Error GoTo Inner\n    If True Then\nInner:\n    End If\nEnd Sub\n")
        #expect(model.diagnostics.contains { $0.code == "unknown-label" })
        #expect(model.symbol(at: Self.at(model, "GoTo Inner", 5)) == nil)
        #expect(model.symbol(at: Self.at(model, "Inner:"))?.kind == .label)       // the declaration itself is a symbol
    }

    @Test func aScopeExtendsToTheEndOfItsEndLine() {
        for eol in ["\n", "\r\n"] {
            let source = ["Version 1.0", "Public Sub Main()", "End Sub   ' trailing", "Dim X As Long", ""].joined(separator: eol)
            let model = Self.analyze(source)
            #expect(model.scope(at: Self.at(model, "' trailing", 2))?.name == "Main")
            #expect(model.scope(at: Self.at(model, "' trailing", 10))?.name == "Main")   // the end of the line
            #expect(model.scope(at: Self.at(model, "Dim X")) == nil)
        }
    }

    @Test func anEmptyArgumentListOfACallStatementHasArgumentZero() {
        let model = Self.analyze("Version 1.0\nPublic Sub Main()\n    Dim X As Long\n    Call Foo()\n    X = F()\n    Call Foo\nEnd Sub\nPrivate Sub Foo()\nEnd Sub\nPrivate Function F() As Long\nEnd Function\n")
        let call = model.signature(at: Self.at(model, "Foo()", 4))
        #expect(call?.callee.name == "Foo" && call?.argumentIndex == 0)
        let function = model.signature(at: Self.at(model, "F()", 2))
        #expect(function?.callee.name == "F" && function?.argumentIndex == 0)
        #expect(model.signature(at: Self.at(model, "Call Foo\n", 8)) == nil)
    }

    @Test func waitForNamesResolveWhenTheStatementIsRejectedAndNextNamesTheForVariable() {
        let model = Self.analyze("""
            Version 1.0
            Dim Owl As Character
            Dim WithEvents Fox As Character
            Const K As Long = 1
            Public Sub Main()
                Dim N As Long
                Wait For Owl.Click(N)
                Wait For Fox.Click(K)
                For N = 1 To 3
                Next N
            End Sub
            """)
        #expect(model.diagnostics.contains { $0.code == "type-mismatch" })
        #expect(model.symbol(at: Self.at(model, "Owl.Click(N)", 10))?.kind == .local)
        #expect(model.symbol(at: Self.at(model, "Owl.Click"))?.name == "Owl")
        #expect(model.symbol(at: Self.at(model, "Owl.Click", 4)) == nil)          // Owl is not WithEvents: no event resolved
        let click = model.symbol(at: Self.at(model, "Fox.Click", 4))
        #expect(click?.kind == .event && click?.container == "Character")      // the invalid capture does not drop the event
        #expect(model.symbol(at: Self.at(model, "(K)", 1))?.kind == .constant)
        #expect(model.symbol(at: Self.at(model, "Next N", 5)) === model.symbol(at: Self.at(model, "For N", 4)))
        #expect(model.symbol(at: Self.at(model, "Next N", 5))?.kind == .local)
    }

    @Test func unresolvedTypesHaveNoTypeName() {
        let model = Self.analyze("""
            Version 1.0
            Private Type Point
                X As Long
            End Type
            Dim Items() As Nope
            Event Moved(ByVal Where As Point, ByVal N As Long)
            Private Sub P(A() As Nope, B As Nope, C As Long)
            End Sub
            """, ScriptEnvironment(interfaces: []))
        #expect(model.diagnostics.contains { $0.code == "unknown-type" })
        let byName = Dictionary(uniqueKeysWithValues: model.symbols.map { ($0.name, $0) })
        #expect(byName["Items"]?.type == nil)
        #expect(byName["A"]?.type == nil && byName["B"]?.type == nil && byName["C"]?.type == "Long")
        #expect(byName["P"]?.parameters?.map(\.type) == [nil, nil, "Long"])
        #expect(byName["P"]?.parameters?.first?.passing == .array)
        #expect(byName["Moved"]?.parameters?.map(\.type) == [nil, "Long"])
    }

    // ───────────────────────────── threads and size ─────────────────────────────

    @Test func queriesAreSafeFromSeveralThreads() {
        let model = Self.analyze(Self.sample)
        let offsets = Array(0..<model.tree.text.utf16.count)
        let expected = offsets.map { model.symbol(at: $0)?.name }
        let failures = Counter()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for (i, o) in offsets.enumerated() {
                if model.symbol(at: o)?.name != expected[i] { failures.add() }
                _ = model.visibleSymbols(at: o)
                _ = model.signature(at: o)
                _ = model.scope(at: o)
            }
        }
        #expect(failures.value == 0)
    }

    @Test func analysisOfALargeDocumentIsFastAndQueriesReuseIt() {
        var text = "Version 1.0\nDim Total As Long\n"
        for p in 0..<300 {
            text += "Private Sub P\(p)(ByVal N As Long)\n    Dim I As Long\n    Dim S As String\n"
            for k in 0..<6 { text += "    For I = 1 To N\n        Total = Total + I * \(k)\n    Next\n" }
            text += "    S = CStr(Total)\nEnd Sub\n"
        }
        let parsed = CharacterScript.parse(text)
        #expect(parsed.success)
        let tree = parsed.tree!
        _ = CharacterScript.analyze(tree)   // warm up
        let clock = ContinuousClock()
        var model: ScriptSemanticModel!
        let analyze = clock.measure { model = CharacterScript.analyze(tree) }
        let length = text.utf16.count
        var found = 0
        let queries = clock.measure {
            for i in 0..<1000 {
                let o = length * i / 1000
                found += model.visibleSymbols(at: o).count + (model.symbol(at: o) == nil ? 0 : 1)
            }
        }
        #expect(found > 0)
        #expect(model.symbols.count == 1 + 300 * 4)
        #expect(analyze < .seconds(2) && queries < .seconds(2))
    }
}

private final class Counter: @unchecked Sendable {
    private var count = 0
    private let lock = DispatchQueue(label: "counter")
    func add() { lock.sync { count += 1 } }
    var value: Int { lock.sync { count } }
}

private extension String {
    func replacingCRLF() -> String { String(unicodeScalars.filter { $0 != "\r" }.map(Swift.Character.init)) }
    func replacingFirst(_ a: String, _ b: String) -> String {
        guard let r = range(of: a) else { return self }
        return replacingCharacters(in: r, with: b)
    }
}
