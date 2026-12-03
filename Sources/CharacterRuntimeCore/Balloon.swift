// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import CharacterRuntimeAcs

public enum BalloonKind: String, Sendable { case speech, thought }

/// A point in the host's logical surface units (for example points on Apple platforms).
public struct AgentPoint: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public static let zero = AgentPoint(x: 0, y: 0)
}

/// Balloon pacing and dismissal settings (Runtime.md §14).
public struct BalloonOptions: Sendable {
    /// Reading time per text element when no speech timing exists.
    public var characterMs = 45.0
    /// Additional reading time per word.
    public var wordMs = 120.0
    /// Shortest paced duration of one Speak/Think without audio.
    public var minimumMs = 1200.0
    /// How long an auto-hiding balloon stays after its request completed.
    public var hideDelayMs = 1500.0
    /// Longest accepted text, in UTF-16 code units.
    public var maxTextLength = 4096
    public init() {}
}

/// The presentation settings of a balloon from the character's balloon block and Style bits. Colors are COLORREF (0x00BBGGRR).
public struct BalloonStyle: Hashable, Sendable {
    public var foreColor: UInt32, backColor: UInt32, borderColor: UInt32
    public var fontName: String
    public var fontHeight: Int32
    public var fontWeight: UInt16
    public var lines: Int, charsPerLine: Int
    public var sizeToText: Bool, autoHide: Bool, autoPace: Bool
    /// The default for characters without a balloon block.
    public static let `default` = BalloonStyle(foreColor: 0x000000, backColor: 0xE1FFFF, borderColor: 0x000000, fontName: "Tahoma", fontHeight: -13,
                                               fontWeight: 400, lines: 2, charsPerLine: 32, sizeToText: false, autoHide: true, autoPace: true)
    public static func forCharacter(style: UInt32, balloon: BalloonMetadata?) -> BalloonStyle {
        var b = BalloonStyle.default
        if let m = balloon {
            b.foreColor = m.foreColor & 0xFFFFFF; b.backColor = m.backColor & 0xFFFFFF; b.borderColor = m.borderColor & 0xFFFFFF
            if !m.fontName.isEmpty { b.fontName = m.fontName }
            if m.fontHeight != 0 { b.fontHeight = m.fontHeight }
            if m.fontWeight != 0 { b.fontWeight = m.fontWeight }
            if m.lines > 0 { b.lines = Int(m.lines) }
            if m.charsPerLine > 0 { b.charsPerLine = Int(m.charsPerLine) }
        }
        b.sizeToText = style & CharacterStyle.sizeToText != 0
        b.autoHide = style & CharacterStyle.noAutoHide == 0
        b.autoPace = style & CharacterStyle.noAutoPace == 0
        return b
    }
}

/// The logical state of an agent's word balloon (no rendering). `lines` are the wrapped lines of the whole text; `visibleLines` the
/// window of at most `style.lines` lines that contains the revealed text.
public struct BalloonState: Sendable {
    public var requestId: Int64
    public var kind: BalloonKind
    public var text: String
    /// Revealed text in UTF-16 units.
    public var revealedLength: Int
    public var visible: Bool
    public var complete: Bool
    public var style: BalloonStyle
    public var lines: [String]
    public var visibleLines: [String]
    public var anchor: AgentPoint
    public static let hidden = BalloonState(requestId: 0, kind: .speech, text: "", revealedLength: 0, visible: false, complete: true, style: .default,
                                            lines: [], visibleLines: [], anchor: .zero)
    /// The revealed part of the text.
    public var revealedText: String {
        let units = Array(text.utf16)
        return String(decoding: units[0..<min(max(revealedLength, 0), units.count)], as: UTF16.self)
    }
}

/// Word wrapping of balloon text (text elements, so diacritics and combining sequences count once).
public enum BalloonLayout {
    /// Wraps at whitespace to at most `charsPerLine` text elements per line; explicit line breaks are kept; words longer than a line are
    /// broken. Returns each line with its UTF-16 start offset.
    public static func wrap(_ text: String, charsPerLine: Int) -> [(start: Int, text: String)] {
        let perLine = max(1, charsPerLine)
        var lines = [(start: Int, text: String)]()
        // "\r\n" → "\n", then "\r" → "\n".
        let source = Array(text.utf16)
        var normalized = [UInt16](); normalized.reserveCapacity(source.count)
        var k = 0
        while k < source.count {
            if source[k] == 0x0D && k + 1 < source.count && source[k + 1] == 0x0A { normalized.append(0x0A); k += 2; continue }
            normalized.append(source[k] == 0x0D ? 0x0A : source[k]); k += 1
        }
        var paragraphStart = 0
        for paragraph in normalized.split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init) {
            var lineStart = -1, line = [UInt16](), lineLength = 0
            for word in SpeechText.words(paragraph) {
                var w = Array(paragraph[word.start..<(word.start + word.length)])
                var wl = SpeechText.length(String(decoding: w, as: UTF16.self))
                if lineLength > 0 && lineLength + 1 + wl > perLine { lines.append((paragraphStart + lineStart, String(decoding: line, as: UTF16.self))); line = []; lineLength = 0 }
                while wl > perLine {
                    if lineLength > 0 { lines.append((paragraphStart + lineStart, String(decoding: line, as: UTF16.self))); line = []; lineLength = 0 }
                    let head = takeElements(w, perLine)
                    lines.append((paragraphStart + word.start + (word.length - w.count), String(decoding: head, as: UTF16.self)))
                    w = Array(w[head.count...]); wl -= perLine
                }
                if lineLength == 0 { lineStart = word.start + (word.length - w.count); line = w; lineLength = wl }
                else { line.append(0x20); line.append(contentsOf: w); lineLength += 1 + wl }
            }
            if lineLength > 0 { lines.append((paragraphStart + lineStart, String(decoding: line, as: UTF16.self))) }
            else if paragraph.isEmpty && !lines.isEmpty { lines.append((paragraphStart, "")) }
            paragraphStart += paragraph.count + 1
        }
        return lines
    }
    static func takeElements(_ units: [UInt16], _ count: Int) -> [UInt16] {
        let s = String(decoding: units, as: UTF16.self)
        var end = s.startIndex, n = 0
        while n < count && end < s.endIndex { end = s.index(after: end); n += 1 }
        return Array(s[s.startIndex..<end].utf16)
    }
}

/// The balloon state machine of one agent.
final class BalloonController {
    private let emit: (AgentEventKind, Double) -> Void
    private(set) var state = BalloonState.hidden
    private var layout: [(start: Int, text: String)] = []
    /// When an auto-hiding balloon hides (nil: no hide is pending). Read by `CharacterAgent.nextDueTime()`.
    private(set) var hideAt: Double?
    init(emit: @escaping (AgentEventKind, Double) -> Void) { self.emit = emit }

    func show(_ time: Double, request: Int64, kind: BalloonKind, text: String, style: BalloonStyle, anchor: AgentPoint, revealAll: Bool) {
        layout = BalloonLayout.wrap(text, charsPerLine: style.charsPerLine); hideAt = nil
        set(time, BalloonState(requestId: request, kind: kind, text: text, revealedLength: revealAll ? text.utf16.count : 0, visible: true, complete: false,
                               style: style, lines: layout.map { $0.text }, visibleLines: [], anchor: anchor))
    }
    /// Reveals the text up to `length` UTF-16 units (monotonic).
    func reveal(_ time: Double, request: Int64, length: Int) {
        guard state.visible && state.requestId == request else { return }
        let clamped = min(max(length, state.revealedLength), state.text.utf16.count)
        if clamped != state.revealedLength { var next = state; next.revealedLength = clamped; set(time, next) }
    }
    func finish(_ time: Double, request: Int64, completed: Bool, hideDelay: Double) {
        guard state.visible && state.requestId == request else { return }
        if completed { var next = state; next.revealedLength = state.text.utf16.count; next.complete = true; set(time, next) }
        if !completed || state.style.autoHide { hideAt = completed ? time + hideDelay : time }
        if let h = hideAt, h <= time { hide(time) }
    }
    func move(_ anchor: AgentPoint) { if state.visible && state.anchor != anchor { state.anchor = anchor } }
    func tick(_ now: Double) { if let t = hideAt, t <= now { hide(t) } }
    func shift(_ delta: Double) { if let h = hideAt { hideAt = h + delta } }
    func hide(_ time: Double) {
        hideAt = nil
        if state.visible { var hidden = BalloonState.hidden; hidden.style = state.style; set(time, hidden) }
    }
    private func set(_ time: Double, _ value: BalloonState) {
        var next = value
        // The visible window: the last `lines` lines that contain revealed text (the balloon scrolls with the speech).
        if next.visible {
            var revealedLine = 0
            for (i, l) in layout.enumerated() where l.start < max(1, next.revealedLength) { revealedLine = i }
            let lines = max(1, next.style.lines), first = max(0, revealedLine - lines + 1)
            next.visibleLines = layout.dropFirst(first).prefix(lines).map { $0.text }
        }
        state = next; emit(.balloon(next), time)
    }
}
