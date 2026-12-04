// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT): the deterministic request scheduler (conformance/specifications/Runtime.md).

import CharacterRuntimeAcs

/// One weighted branch record: target frame and probability in percent.
public struct WeightedBranch: Hashable, Sendable {
    public let target: Int
    public let percent: Int
    public init(target: Int, percent: Int) { self.target = target; self.percent = percent }
}

/// The playback view of one frame: duration in milliseconds, exit value, branch records and image presence.
public struct BranchFrame: Hashable, Sendable {
    public let durationMs: Int
    public let exitFrame: Int
    public let branches: [WeightedBranch]
    /// The frame has image layers (presentation rule for zero-duration frames, Runtime.md §7).
    public let hasImages: Bool
    public init(durationMs: Int, exitFrame: Int, branches: [WeightedBranch], hasImages: Bool = true) {
        self.durationMs = durationMs; self.exitFrame = exitFrame; self.branches = branches; self.hasImages = hasImages
    }
    /// The playback frames of an ACS animation.
    public static func frames(of animation: Animation) -> [BranchFrame] {
        animation.frames.map { f in
            BranchFrame(durationMs: Int(f.durationTicks) * 10, exitFrame: Int(f.exitFrame),
                        branches: f.branches.map { WeightedBranch(target: Int($0 & 0xffff), percent: Int($0 >> 16)) }, hasImages: !f.layers.isEmpty)
        }
    }
}

/// An animation as the scheduler plays it.
public struct PlaybackAnimation: Sendable {
    public let name: String
    public let returnType: UInt8
    public let returnName: String
    public let frames: [BranchFrame]
    public init(name: String, returnType: UInt8, returnName: String, frames: [BranchFrame]) {
        self.name = name; self.returnType = returnType; self.returnName = returnName; self.frames = frames
    }
}

/// Exit values of a frame.
public enum ExitFrameValues {
    public static let `continue` = -2
    public static let endPath = -1
}

/// The branch-selection rule (verified against Microsoft Agent 6.1): every frame with at least one record draws one sample in [0, 100);
/// records are walked cumulatively in order; the first whose cumulative sum exceeds the sample wins; a sample at or above the sum
/// continues sequentially. A chosen target outside the animation continues sequentially.
public enum BranchSelection {
    public static func samples(_ branches: [WeightedBranch]) -> Bool { !branches.isEmpty }
    public static func target(_ branches: [WeightedBranch], _ sample: Int) -> Int? {
        var sample = sample
        for branch in branches { if sample < branch.percent { return branch.target }; sample -= branch.percent }
        return nil
    }
    public static func next(_ branches: [WeightedBranch], _ sample: Int, frame: Int, frameCount: Int) -> Int {
        if let t = target(branches, sample), t >= 0 && t < frameCount { return t }
        return frame + 1
    }
}

public enum RequestStatus: String, Sendable { case queued, running, completed, cancelled, failed }

/// Why a request reached its terminal state (Runtime.md §4).
public enum RequestEndReason: String, Sendable {
    case none, completed
    /// Cancelled by its handle or by an immediate cancel-all (reset).
    case cancelledByCaller = "cancelled-by-caller"
    /// Cancelled by an interrupting request, or superseded while interruptible (states, idle).
    case interrupted
    /// Cancelled by StopAll.
    case stopped
    /// Cancelled because its agent was disposed.
    case disposed
    case failed
}

/// The kinds of runtime requests (an option set for StopAll masks).
public struct RequestKind: OptionSet, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let play = RequestKind(rawValue: 1), state = RequestKind(rawValue: 2), show = RequestKind(rawValue: 4), hide = RequestKind(rawValue: 8)
    public static let move = RequestKind(rawValue: 16), gesture = RequestKind(rawValue: 32), speak = RequestKind(rawValue: 64), think = RequestKind(rawValue: 128)
    public static let wait = RequestKind(rawValue: 256), idle = RequestKind(rawValue: 512)
    public static let all: RequestKind = [.play, .state, .show, .hide, .move, .gesture, .speak, .think, .wait, .idle]
    /// What StopAll stops by default: everything except visibility transitions.
    public static let stopAllDefault: RequestKind = all.subtracting([.show, .hide])
    /// The canonical name of a single kind (play, state, show, hide, move, gesture, speak, think, wait, idle).
    public var name: String {
        switch self {
        case .play: return "play"; case .state: return "state"; case .show: return "show"; case .hide: return "hide"; case .move: return "move"
        case .gesture: return "gesture"; case .speak: return "speak"; case .think: return "think"; case .wait: return "wait"; case .idle: return "idle"
        default: return "none"
        }
    }
    public var description: String { name }
    public init?(name: String) {
        guard let kind = [RequestKind.play, .state, .show, .hide, .move, .gesture, .speak, .think, .wait, .idle].first(where: { $0.name == name }) else { return nil }
        self = kind
    }
}

/// The portable codes of failed requests (normative; the reason text is not).
public enum RequestFailureCodes {
    public static let unknownAnimation = "unknown-animation"
    public static let unavailableAnimation = "unavailable-animation"
    public static let invalidAnimation = "invalid-animation"
    public static let unknownState = "unknown-state"
    public static let stateUnusable = "state-unusable"
    public static let resource = "resource"
    public static let queueLimit = "queue-limit"
    public static let updateLimit = "update-limit"
    public static let transitionLimit = "transition-limit"
    public static let effectDuration = "effect-duration"
    public static let randomSample = "random-sample"
    public static let refused = "refused"
}

/// The scheduler's record of one request.
public struct AnimationRequest: Sendable {
    public let id: Int64
    public let name: String
    public var status: RequestStatus
    public var detail: String
    public let stateName: String?
    public let kind: RequestKind
    public var reason: RequestEndReason = .none
    public let queuedAtMs: Double
    public var startedAtMs: Double?
    public var endedAtMs: Double?
    public var failureCode = ""
    public var isTerminal: Bool { status == .completed || status == .cancelled || status == .failed }
}

/// A scheduler trace record (the diagnostic format; typed events are `AgentEvent`).
public struct AnimationEvent: Hashable, Sendable {
    public let timeMs: Double
    public let requestId: Int64
    public let kind: String
    public let animationIndex: Int
    public let frameIndex: Int
    public let detail: String
}

/// What the scheduler knows when a request starts.
public struct RequestStartContext: Sendable {
    public let timeMs: Double
    public let shownAnimation: Int
    public let shownFrame: Int
}

/// Non-animation work of a request (movement, speech, visibility, waiting), driven by the scheduler at logical times.
public protocol RequestActivity: AnyObject {
    func begin(_ time: Double)
    /// The logical time at which the activity finished (≤ now), or nil while it is still running.
    func poll(_ now: Double, floor: Double) -> Double?
    func end(_ time: Double, status: RequestStatus, reason: RequestEndReason)
    /// Moves the activity's times by `delta` (resume after a pause).
    func shift(_ delta: Double)
    /// A note for the completed request's detail.
    var note: String? { get }
    /// The logical time of the activity's next scheduled work once it began (an event it emits, or the time it finishes), or nil when that
    /// time is not known yet (it waits for something outside this agent: another agent's request, a speech provider). A time not later
    /// than the time already processed means the work became due asynchronously and is processed by the next update. Read-only: it
    /// changes nothing (`CharacterAgent.nextDueTime()`, Runtime.md §4.7).
    ///
    /// Custom activities must implement it whenever they finish or emit events at a logical time: the default (nil, "not known") never
    /// wakes a host that sleeps until `nextDueTime()`, so such an activity would stall an R2-driven host.
    func nextDue() -> Double?
}

extension RequestActivity {
    public func shift(_ delta: Double) {}
    public var note: String? { nil }
    public func nextDue() -> Double? { nil }
}

/// A request as submitted to `AnimationScheduler.submit`.
public final class RequestPlan {
    public var kind: RequestKind = .play
    public var name: String
    /// A fixed animation, validated at submission.
    public var animation: String?
    /// An animation chosen when the request starts; nil result = no animation.
    public var chooseAnimation: ((RequestStartContext) -> String?)?
    public var stateName: String?
    public var activity: RequestActivity?
    /// The animation plays until the activity finishes, then leaves through the current frame's exit (looping Moving/Speaking).
    public var holdUntilActivityDone = false
    /// States and idle: a later request preempts this one; it is skipped when it would start while later requests are queued.
    public var interruptible = false
    /// When set, the request fails at submission with this reason.
    public var refusal: String?
    public var refusalCode: String?
    /// Host data carried with the request.
    public var tag: AnyObject?
    var legacy = false
    public init(kind: RequestKind = .play, name: String) { self.kind = kind; self.name = name }
}

/// Supplies idle requests while the scheduler has nothing to do.
public protocol IdleSource: AnyObject {
    func next(idleSince: Double, now: Double) -> (due: Double, plan: RequestPlan)?
    /// A request that is not idle was submitted.
    func activity(_ time: Double)
    /// The time at which `next` would return an idle request (the same rule, without creating one), or nil when idle is not eligible now.
    /// Read-only (`AnimationScheduler.nextDue()`).
    ///
    /// Custom idle sources must implement it: the default (nil) hides their idle requests from `nextDueTime()`, so a host that sleeps
    /// until that time would never start them.
    func due(idleSince: Double) -> Double?
}

extension IdleSource {
    public func due(idleSince: Double) -> Double? { nil }
}

/// The streaming, bounded request scheduler: one FIFO queue for every request kind, graceful cancellation, masked StopAll, idle requests,
/// exit paths and named returns. Not thread-safe: its owner serializes access. Rules: conformance/specifications/Runtime.md.
public final class AnimationScheduler {
    let animations: [PlaybackAnimation]
    private var names: [[UInt16]: Int] = [:]
    private var queue: [Int64] = []
    private var requests: [Int64: AnimationRequest] = [:]
    private var plans: [Int64: RequestPlan] = [:]
    public let random: RandomSource
    private var events: [AnimationEvent] = []
    private let queueLimit: Int, transitionLimit: Int
    private var serial: Int64 = 0, active: Int64 = 0
    private var destination = -1, animation = -1, frame = -1, previousAnimation = -1, previousFrame = -1, lastTimed = -1, transitions = 0
    private var anchor = 0.0, offset: Int64 = 0
    private var clock = 0.0, pausedAt = 0.0, idleSince = 0.0, lastEmitted = 0.0
    private var audioUntil = 0.0
    private var silentExit = false, pendingExit = false
    private var startedFrom: (animation: Int, frame: Int, exit: Bool) = (-1, -1, false)
    private var presentedOwn = false
    private var exitSteps = 0
    private var exitVisited = Set<Int>()
    private var presentedAnimation = -1, presentedFrame = -1, eventAnimation = -1, eventFrame = -1
    private var activePlan: RequestPlan?
    private var activityBegun = false, activityDone = false, released = false, holding = false
    private var returning = false, exitPath = false, entered = false, haveClock = false
    private let unavailable: [[UInt16]: String]

    /// Nominal effect duration of a frame's sound (for completion waiting).
    public var effectDurationMs: ((Int, Int) -> Double)?
    /// Called for every status change of a request, inside the operation that caused it.
    public var requestChanged: ((AnimationRequest) -> Void)?
    /// Checks an animation chosen at start time (resources, sounds); returns a refusal or nil.
    public var prepareAnimation: ((Int) -> String?)?
    /// Idle request source; nil = no idle requests.
    public weak var idle: IdleSource?

    public private(set) var isPaused = false
    public var isRunning: Bool { active != 0 }
    public var activeRequestId: Int64 { active }
    public var animationIndex: Int { animation }
    public var frameIndex: Int { lastTimed }
    /// The animation of the presented frame (−1 = none); it stays after the request ends (Runtime.md §7).
    public var presentedAnimationIndex: Int { presentedAnimation }
    public var presentedFrameIndex: Int { presentedFrame }
    /// Bound of one random exit path in transitions.
    public static let exitPathLimit = 256
    public var queueCount: Int { queue.count }
    public var isHolding: Bool { active != 0 && holding }
    public var destinationIndex: Int { active != 0 ? destination : -1 }
    public var queuedIds: [Int64] { queue }
    public var clockMs: Double { clock }
    public var pendingEventCount: Int { events.count }
    public var playbackAnimations: [PlaybackAnimation] { animations }

    /// - Parameter unavailable: animations the character names but cannot provide, by name, with the reason.
    public init(_ source: [PlaybackAnimation], random: RandomSource, maxQueue: Int = 32, maxTransitions: Int = 100_000,
                unavailable: [String: String] = [:]) throws {
        if maxQueue < 1 || maxTransitions < 1 { throw InvalidArgumentError("Limits must be positive.") }
        animations = source
        for (i, a) in animations.enumerated() {
            let key = OrdinalText.foldKey(a.name)
            if names[key] != nil { throw InvalidArgumentError("Ambiguous animation name: " + a.name) }
            names[key] = i
        }
        var u = [[UInt16]: String]()
        for (k, v) in unavailable { u[OrdinalText.foldKey(k)] = v }
        self.unavailable = u
        self.random = random; queueLimit = maxQueue; transitionLimit = maxTransitions
    }

    /// The scheduler of an ACS character.
    public static func create(_ character: Character, random: RandomSource, unavailable: [String: String] = [:]) throws -> AnimationScheduler {
        if character.animations.contains(where: { $0.uninterpretedTrailingBytes != 0 }) { throw UnsupportedError("Request playback refuses uninterpreted animation tails.") }
        return try AnimationScheduler(character.animations.map { PlaybackAnimation(name: $0.name, returnType: $0.returnType, returnName: $0.returnName,
                                                                                  frames: BranchFrame.frames(of: $0)) },
                                      random: random, unavailable: unavailable)
    }

    /// The animation's index (matched ignoring case), or −1.
    public func indexOf(_ name: String) -> Int { names[OrdinalText.foldKey(name)] ?? -1 }
    /// The request record, or nil when unknown (never submitted, or evicted from the bounded history).
    public func find(_ id: Int64) -> AnimationRequest? { requests[id] }
    /// The plan of a queued or running request (nil once terminal).
    public func planOf(_ id: Int64) -> RequestPlan? { plans[id] }
    private func unavailableReason(_ name: String) -> String? { unavailable[OrdinalText.foldKey(name)] }

    private func observe(_ now: Double) {
        precondition(now.isFinite && now >= 0 && (!haveClock || now >= clock), "Supply a finite monotonic timestamp.")
        clock = now; haveClock = true
    }
    private func emit(_ time: Double, _ kind: String, _ detail: String = "", a: Int = -1, f: Int = -1, id: Int64? = nil) {
        events.append(AnimationEvent(timeMs: time, requestId: id ?? active, kind: kind, animationIndex: a, frameIndex: f, detail: detail))
        lastEmitted = max(lastEmitted, time)
    }
    private func set(_ id: Int64, _ value: AnimationRequest) { requests[id] = value; requestChanged?(value) }
    private func end(_ id: Int64, _ status: RequestStatus, _ reason: RequestEndReason, _ time: Double, _ detail: String) {
        var r = requests[id]!; r.status = status; r.detail = detail; r.reason = reason; r.endedAtMs = time
        set(id, r)
        if let plan = plans.removeValue(forKey: id), let activity = plan.activity { activity.end(time, status: status, reason: reason) }
    }

    /// Submits a Play (or a legacy state request when `stateName` is given).
    @discardableResult
    public func request(_ name: String, _ now: Double, interrupt: Bool = false, stateName: String? = nil) -> Int64 {
        let plan = RequestPlan(kind: stateName == nil ? .play : .state, name: name)
        plan.animation = name; plan.stateName = stateName; plan.interruptible = stateName != nil; plan.legacy = true
        return submit(plan, now, interrupt: interrupt)
    }

    /// Submits a request of any kind. Returns its id; problems never throw, they fail the request.
    @discardableResult
    public func submit(_ plan: RequestPlan, _ now: Double, interrupt: Bool = false) -> Int64 {
        var interrupt = interrupt
        update(now)
        // Any request preempts a running interruptible request (states and idle).
        if !(plan.legacy && plan.stateName != nil) && active != 0 && activePlan?.interruptible == true { interrupt = true }
        serial += 1; let id = serial
        prune()
        requests[id] = AnimationRequest(id: id, name: plan.name, status: .queued, detail: "", stateName: plan.stateName, kind: plan.kind, queuedAtMs: now)
        plans[id] = plan
        requestChanged?(requests[id]!)
        if plan.kind != .idle { idle?.activity(now) }
        if let refusal = plan.refusal { fail(id, now, refusal, plan.refusalCode ?? RequestFailureCodes.refused); return id }
        if let name = plan.animation {
            guard let target = names[OrdinalText.foldKey(name)] else {
                if let why = unavailableReason(name) { fail(id, now, why, RequestFailureCodes.unavailableAnimation) }
                else { fail(id, now, "Unknown animation: " + name, RequestFailureCodes.unknownAnimation) }
                return id
            }
            if let problem = validate(target) { fail(id, now, problem, RequestFailureCodes.invalidAnimation); return id }
        }
        if !interrupt && queue.count >= queueLimit { fail(id, now, "Queue limit reached.", RequestFailureCodes.queueLimit); return id }
        var fromAnimation = previousAnimation, fromFrame = previousFrame, fromExit = pendingExit
        let wasActive = isRunning
        if interrupt {
            if wasActive && !holding { emitRest(now); (fromAnimation, fromFrame, fromExit) = stopCursor() }
            else if !wasActive { fromExit = pendingExit }
            cancelRequests(now, .interrupted); isPaused = false
        }
        emit(now, "queued", id: id)
        if let state = plan.stateName { emit(now, "state", state, id: id) }
        queue.append(id)
        if !isRunning && !isPaused { startNext(now, fromAnimation, fromFrame, interrupt ? fromExit : pendingExit) }
        return id
    }

    /// Keeps a bounded terminal history (127 records); active and pending requests are never evicted.
    private func prune() {
        let excess = requests.count - 127
        if excess <= 0 { return }
        let terminal = requests.values.filter { $0.status != .queued && $0.status != .running }.map { $0.id }.sorted()
        for id in terminal.prefix(excess) { requests.removeValue(forKey: id) }
    }

    /// The validation of an animation's records; nil when it can be played.
    private func validate(_ index: Int) -> String? {
        let a = animations[index]
        if a.returnType > 2 { return "Unsupported return type in " + a.name }
        if a.frames.contains(where: { $0.durationMs < 0 || $0.branches.contains { $0.percent < 0 } }) { return "Unsupported duration or branch probability." }
        if a.frames.contains(where: { $0.branches.count > 3 }) { return "Unsupported branch count in " + a.name }
        return nil
    }

    /// The first frame of the exit path that leaves `frame` of `a`, or −1 when there is none.
    private func exitStart(_ a: PlaybackAnimation, _ frame: Int) -> Int {
        let f = a.frames[frame]
        if f.exitFrame >= 0 { return f.exitFrame < a.frames.count ? f.exitFrame : -1 }
        if f.exitFrame != ExitFrameValues.continue { return -1 }
        var next = frame + 1
        if BranchSelection.samples(f.branches) {
            let sample = random.nextPercent()
            if sample >= 0 && sample < 100 { next = BranchSelection.next(f.branches, sample, frame: frame, frameCount: a.frames.count) }
        }
        return next < a.frames.count ? next : -1
    }

    private func fail(_ id: Int64, _ now: Double, _ reason: String, _ code: String) {
        requests[id]?.failureCode = code
        end(id, .failed, .failed, now, reason); emit(now, "failed", reason, id: id)
    }

    private func cancelRequests(_ now: Double, _ reason: RequestEndReason) {
        for id in ([active] + queue) where id != 0 { end(id, .cancelled, reason, now, "Cancelled by caller."); emit(now, "cancelled", id: id) }
        queue.removeAll(); if active != 0 { idleSince = now }
        active = 0; entered = false; activePlan = nil; holding = false
    }

    /// Cancels every request immediately: no exit path, no return; the pending return is forgotten.
    public func cancelAll(_ now: Double, reason: RequestEndReason = .cancelledByCaller) {
        update(now); cancelRequests(now, reason)
        previousAnimation = -1; previousFrame = -1; animation = -1; frame = -1; lastTimed = -1
        isPaused = false; pendingExit = false; idleSince = now
        presentedAnimation = -1; presentedFrame = -1; eventAnimation = -1; eventFrame = -1
    }

    /// Cancels one request. A queued request is removed; the running request stops gracefully (its exit branch plays before the next
    /// animation). False when the request is unknown or already terminal.
    @discardableResult
    public func cancel(_ id: Int64, _ now: Double, reason: RequestEndReason = .cancelledByCaller) -> Bool {
        update(now)
        guard let request = requests[id], !request.isTerminal else { return false }
        if request.status == .queued {
            queue.removeAll { $0 == id }
            end(id, .cancelled, reason, now, "Cancelled by caller."); emit(now, "cancelled", id: id)
            return true
        }
        stopActive(now, reason)
        if !isPaused && !queue.isEmpty { startNext(now, previousAnimation, previousFrame, pendingExit) }
        return true
    }

    /// Gracefully cancels every queued and running request whose kind is in `kinds`. Returns the number cancelled.
    @discardableResult
    public func stopAll(_ now: Double, kinds: RequestKind = .stopAllDefault) -> Int {
        update(now)
        var count = 0
        var keep = [Int64]()
        for id in queue {
            if !requests[id]!.kind.isDisjoint(with: kinds) { end(id, .cancelled, .stopped, now, "Cancelled by caller."); emit(now, "cancelled", id: id); count += 1 }
            else { keep.append(id) }
        }
        queue = keep
        if active != 0 && !requests[active]!.kind.isDisjoint(with: kinds) { stopActive(now, .stopped); count += 1 }
        if !isRunning && !isPaused && !queue.isEmpty { startNext(now, previousAnimation, previousFrame, pendingExit) }
        return count
    }

    private func stopActive(_ now: Double, _ reason: RequestEndReason) {
        let hold = holding; let id = active
        emitRest(now)
        let cursor = hold ? (-1, -1, false) : stopCursor()
        end(id, .cancelled, reason, now, "Cancelled by caller."); emit(now, "cancelled", id: id)
        active = 0; entered = false; activePlan = nil; holding = false; idleSince = now
        if !hold { (previousAnimation, previousFrame, pendingExit) = cursor }
    }

    /// What a stop or interrupt of the running animation request leaves pending.
    private func stopCursor() -> (Int, Int, Bool) {
        if !presentedOwn { return startedFrom.exit ? (startedFrom.animation, startedFrom.frame, startedFrom.exit) : (-1, -1, false) }
        if !returning && animation >= 0 && frame >= animations[animation].frames.count { return (animation, lastTimed, false) }
        if lastTimed >= 0 { return (animation, lastTimed, true) }
        return eventFrame >= 0 ? (eventAnimation, eventFrame, true) : (-1, -1, false)
    }

    /// A zero-duration frame with images that ends the reached path is the resting image (`rest` record).
    private func emitRest(_ time: Double) {
        if presentedFrame >= 0 && (presentedAnimation != eventAnimation || presentedFrame != eventFrame) {
            emit(time, "rest", "", a: presentedAnimation, f: presentedFrame); eventAnimation = presentedAnimation; eventFrame = presentedFrame
        }
    }

    /// Show without a usable Showing animation: nothing is presented until an animation draws (`clear` record).
    func clearPresentation(_ time: Double) {
        let had = presentedFrame >= 0 || eventFrame >= 0
        presentedAnimation = -1; presentedFrame = -1; eventAnimation = -1; eventFrame = -1
        if had { emit(time, "clear") }
    }

    /// Fast Show: presents the resting presentation of `index` without playing it.
    func presentResting(_ index: Int, _ time: Double) {
        presentedAnimation = -1; presentedFrame = -1
        if index >= 0 && index < animations.count {
            for (i, f) in animations[index].frames.enumerated() where f.durationMs > 0 || f.hasImages { presentedAnimation = index; presentedFrame = i }
        }
        if presentedFrame >= 0 { emitRest(time) } else { clearPresentation(time) }
    }

    /// Sets the idle reference of a scheduler that has processed nothing yet: its owner's creation time, from which the first idle delay of
    /// an agent that never had a request counts (Runtime.md §12, §4.7: before the first advance the processed time is the clock's time at
    /// creation).
    func startIdleReference(_ time: Double) { if !haveClock { idleSince = time } }
    public func pause(_ now: Double) {
        update(now)
        if !isPaused { isPaused = true; pausedAt = now; emit(now, "paused") }
    }
    public func resume(_ now: Double) {
        observe(now)
        if isPaused {
            let delta = now - pausedAt
            if isRunning { anchor += delta; audioUntil += delta; activePlan?.activity?.shift(delta) }
            idleSince += delta
            isPaused = false; emit(now, "resumed")
        }
        if !isRunning && !queue.isEmpty { startNext(now, previousAnimation, previousFrame, pendingExit) }
    }

    private func startNext(_ now: Double, _ fromAnimation: Int, _ fromFrame: Int, _ interrupted: Bool) {
        if queue.isEmpty { return }
        active = queue.removeFirst(); let plan = plans[active]!
        if !plan.legacy && plan.interruptible && !queue.isEmpty {
            // Skipped: an interruptible request never delays requests submitted after it.
            let skipped = active; active = 0
            end(skipped, .cancelled, .interrupted, now, "Superseded by a later request."); emit(now, "cancelled", id: skipped)
            startNext(now, fromAnimation, fromFrame, interrupted); return
        }
        activePlan = plan; activityBegun = false; activityDone = false; released = false; holding = false; presentedOwn = false
        startedFrom = (fromAnimation, fromFrame, interrupted)
        var target = plan.animation.map { names[OrdinalText.foldKey($0)]! } ?? -1
        transitions = 0; audioUntil = now; silentExit = interrupted
        var r = requests[active]!; r.status = .running; r.startedAtMs = now; set(active, r)
        var refusal: String?, refusalCode: String?
        if plan.animation == nil, let choose = plan.chooseAnimation {
            if let chosen = choose(RequestStartContext(timeMs: now, shownAnimation: presentedAnimation, shownFrame: presentedFrame)) {
                if let index = names[OrdinalText.foldKey(chosen)] {
                    target = index
                    if let problem = validate(target) { refusal = problem; refusalCode = RequestFailureCodes.invalidAnimation }
                } else {
                    target = -1
                    let why = unavailableReason(chosen)
                    refusal = why ?? "Unknown animation: " + chosen
                    refusalCode = why != nil ? RequestFailureCodes.unavailableAnimation : RequestFailureCodes.unknownAnimation
                }
            }
        }
        if refusal == nil && !plan.legacy && target >= 0 { refusal = prepareAnimation?(target); refusalCode = RequestFailureCodes.resource }
        destination = target
        emit(now, "started", a: destination)
        if let refusal { failActive(now, refusal, refusalCode ?? RequestFailureCodes.refused); return }
        if target < 0 {
            // No animation of its own: keep showing the current frame and keep the pending return for the next animation request.
            previousAnimation = fromAnimation; previousFrame = fromFrame; pendingExit = interrupted
            holding = true; setDeadline(now); beginActivity(now); return
        }
        previousAnimation = -1; previousFrame = -1; pendingExit = false
        var returnAnimation = -1, returnFrame = -1, useExit = false
        if fromAnimation >= 0 {
            let prior = animations[fromAnimation]
            // Exit paths follow a stop or interrupt only; ReturnType 0 plays its named return after natural completion.
            if interrupted && fromFrame >= 0 {
                returnFrame = exitStart(prior, fromFrame); useExit = returnFrame >= 0; returnAnimation = useExit ? fromAnimation : -1
            } else if prior.returnType == 0 {
                if let index = names[OrdinalText.foldKey(prior.returnName)] { returnAnimation = index; returnFrame = 0 }
                else {
                    emit(now, "return-skipped", unavailableReason(prior.returnName).map { "Named return \(prior.returnName) of \(prior.name) is unavailable: \($0)" }
                         ?? "Named return \(prior.returnName) of \(prior.name) does not exist.", a: fromAnimation)
                    returnAnimation = -1
                }
            }
        }
        var returnProblem: String? = returnAnimation >= 0 ? validate(returnAnimation) : nil
        if returnProblem == nil && !plan.legacy && returnAnimation >= 0, let refusal = prepareAnimation?(returnAnimation) { returnProblem = refusal }
        if let returnProblem {
            // A return that cannot play is skipped, never a reason to fail the request that follows it.
            emit(now, "return-skipped", returnProblem, a: returnAnimation); returnAnimation = -1
        }
        returning = returnAnimation >= 0; exitPath = returning && useExit; exitSteps = 0; exitVisited.removeAll()
        if exitPath { exitVisited.insert(returnFrame) }
        begin(returning ? returnAnimation : destination, returning ? returnFrame : 0, now,
              returning ? (useExit ? (interrupted ? "interrupt-exit" : "exit-return") : "named-return") : "animation")
    }

    private func setDeadline(_ value: Double) { anchor = value; offset = 0 }
    private var deadline: Double { anchor + Double(offset) }

    private func begin(_ a: Int, _ f: Int, _ time: Double, _ cause: String) {
        animation = a; frame = f; lastTimed = -1; setDeadline(time); entered = false; emit(time, "transition", cause, a: a, f: f)
        if cause == "animation" { beginActivity(time) }
    }
    private func beginActivity(_ time: Double) {
        guard !activityBegun, let plan = activePlan else { return }
        activityBegun = true; plan.activity?.begin(time)
        if plan.activity == nil { activityDone = true }
    }
    private func failActive(_ time: Double, _ reason: String, _ code: String) {
        fail(active, time, reason, code); active = 0; activePlan = nil; holding = false; idleSince = time
        // A request that failed before it reached a frame of its own leaves the inherited exit cursor pending.
        (previousAnimation, previousFrame, pendingExit) = presentedOwn ? (-1, -1, false) : (startedFrom.animation, startedFrom.frame, startedFrom.exit)
    }
    private func complete(_ time: Double, _ a: Int) {
        emitRest(time)
        end(active, .completed, .completed, time, activePlan?.activity?.note ?? "")
        emit(time, "completed", a: a); active = 0; activePlan = nil; holding = false; idleSince = time
    }
    /// Leaves a held (looping) animation when its activity finished: through an explicit exit target of the current frame, or at once.
    private func release(_ time: Double) {
        released = true; activityDone = true
        let a = animations[animation]
        let from = lastTimed >= 0 ? lastTimed : min(frame, a.frames.count - 1)
        var exit = -1
        if from >= 0 && from < a.frames.count { let e = a.frames[from].exitFrame; if e >= 0 && e < a.frames.count { exit = e } }
        setDeadline(time); entered = false
        if exit >= 0 {
            frame = exit; exitPath = true; exitSteps = 0; exitVisited.removeAll(); exitVisited.insert(exit)
            emit(time, "transition", "release-exit", a: animation, f: frame)
        } else { frame = a.frames.count }
    }

    /// Advances the scheduler to `now` (monotonic).
    public func update(_ now: Double) {
        let floor = haveClock ? max(clock, lastEmitted) : now
        observe(now); if isPaused { return }
        var steps = 0
        while true {
            if run(now, floor, &steps) || isPaused || isRunning || !queue.isEmpty { break }
            guard let idleSource = idle, let next = idleSource.next(idleSince: idleSince, now: now) else { break }
            let due = max(next.due, max(idleSince, lastEmitted))
            if due > now { break }
            serial += 1; let id = serial; prune()
            requests[id] = AnimationRequest(id: id, name: next.plan.name, status: .queued, detail: "", stateName: next.plan.stateName, kind: .idle, queuedAtMs: due)
            plans[id] = next.plan; requestChanged?(requests[id]!)
            emit(due, "queued", id: id)
            if let state = next.plan.stateName { emit(due, "state", state, id: id) }
            queue.append(id)
            startNext(due, previousAnimation, previousFrame, pendingExit)
            steps += 1
            if steps > 2048 { break }
        }
    }

    /// Releases a held animation whose activity finished no later than the current deadline.
    private func releaseDue(_ a: PlaybackAnimation, _ now: Double, _ floor: Double) -> Bool {
        guard !returning, !released, activityBegun, let plan = activePlan, plan.holdUntilActivityDone, let held = plan.activity, frame < a.frames.count else { return false }
        guard let r = held.poll(now, floor: floor), r <= deadline else { return false }
        release(max(r, lastEmitted)); return true
    }

    /// The bounded update pump. Returns true when it stopped while a request is waiting for a later time.
    private func run(_ now: Double, _ floor: Double, _ steps: inout Int) -> Bool {
        while isRunning || !queue.isEmpty {
            steps += 1
            if steps > 2048 {
                if isRunning { failActive(now, "Per-update transition limit.", RequestFailureCodes.updateLimit) }
                cancelRequests(now, .failed); break
            }
            if !isRunning { startNext(deadline, previousAnimation, previousFrame, pendingExit); if !isRunning { continue } }
            if holding {
                let done: Double? = activePlan?.activity == nil ? deadline : activePlan!.activity!.poll(now, floor: floor)
                guard let done else { return true }
                let end = max(done, deadline)
                if end > now { setDeadline(end); return true }
                activityDone = true; complete(end, -1); setDeadline(end); continue
            }
            let a = animations[animation]
            if releaseDue(a, now, floor) { continue }
            if deadline > now { return true }
            let time = deadline
            if !entered {
                transitions += 1
                if transitions > transitionLimit { failActive(time, "Total transition limit.", RequestFailureCodes.transitionLimit); continue }
                if frame >= a.frames.count {
                    if returning { returning = false; exitPath = false; begin(destination, 0, time, "animation"); continue }
                    if !activityDone && activityBegun, let activity = activePlan?.activity {
                        guard let finished = activity.poll(now, floor: floor) else { return true }
                        if finished > time { setDeadline(finished); continue }
                        activityDone = true
                    }
                    if audioUntil > time { setDeadline(audioUntil); continue }
                    previousAnimation = animation; previousFrame = lastTimed
                    complete(time, animation); continue
                }
                let f = a.frames[frame]; entered = true; presentedOwn = true
                if f.durationMs > 0 || f.hasImages { presentedAnimation = animation; presentedFrame = frame }
                if f.durationMs > 0 {
                    lastTimed = frame; eventAnimation = animation; eventFrame = frame
                    emit(time, "frame", returning ? "return" : "animation", a: animation, f: frame)
                    if !(returning && silentExit), let effect = effectDurationMs {
                        let duration = effect(animation, frame)
                        if !duration.isFinite || duration < 0 || duration > 60_000 { failActive(time, "Invalid effect duration.", RequestFailureCodes.effectDuration); continue }
                        audioUntil = max(audioUntil, time + duration)
                    }
                } else { emit(time, "control", returning ? "return" : "animation", a: animation, f: frame) }
                offset += Int64(f.durationMs)
                if deadline > now { return true }
                // A held animation may be released before this frame ends.
                if releaseDue(a, now, floor) { continue }
            }
            // Leaving the frame (branch draw, exit transition, exit-cycle) happens at its end, also when it was entered in this same pass
            // (Runtime.md §2: coarse and fine host ticks give the same logical times).
            let leave = deadline
            let current = a.frames[frame]; var next = frame + 1; var drew = false
            if exitPath && current.exitFrame >= 0 && current.exitFrame < a.frames.count { next = current.exitFrame }
            else if exitPath && current.exitFrame != ExitFrameValues.continue { next = a.frames.count }
            else if BranchSelection.samples(current.branches) {
                let sample = random.nextPercent(); drew = true
                if sample < 0 || sample >= 100 { failActive(leave, "Invalid random sample.", RequestFailureCodes.randomSample); continue }
                next = BranchSelection.next(current.branches, sample, frame: frame, frameCount: a.frames.count)
            }
            if exitPath && next < a.frames.count {
                if drew { exitVisited.removeAll() }
                let fresh = exitVisited.insert(next).inserted
                if !fresh { emitExitCycle(a, leave, next, limit: false); next = a.frames.count }
                else {
                    exitSteps += 1
                    if exitSteps > AnimationScheduler.exitPathLimit { emitExitCycle(a, leave, next, limit: true); next = a.frames.count }
                }
            }
            frame = next; entered = false
        }
        return false
    }

    private func emitExitCycle(_ a: PlaybackAnimation, _ time: Double, _ next: Int, limit: Bool) {
        // Never reproduce the native exit-cycle hang: end the path here and report it.
        emit(time, "exit-cycle", "Exit path of \(a.name) ended at frame \(frame + 1): "
             + (limit ? "more than \(AnimationScheduler.exitPathLimit) exit transitions." : "frame \(next + 1) repeats without a random branch (cycle)."),
             a: animation, f: frame)
    }

    /// Records emitted since the last drain.
    public func drainEvents() -> [AnimationEvent] { let result = events; events.removeAll(); return result }

    /// The earliest logical time at which `update` has work that it has not processed yet, or nil (paused, or nothing scheduled): the end
    /// of the frame being shown (the next transition of the request's animation, also on exit paths and returns), the end of the
    /// sound-effect clips a finished animation waits for, the activity's next work while the request holds no animation, while a held
    /// animation waits for its activity, or after an animation that waits for its activity, and the due time of the next idle request. A
    /// value not later than `clockMs` is work that became due asynchronously (a provider or another agent finished after this scheduler
    /// processed that time). Read-only: nothing changes (Runtime.md §4.7).
    public func nextDue() -> Double? {
        if isPaused { return nil }
        var due: Double?
        func least(_ t: Double?) { if let v = t, due == nil || v < due! { due = v } }
        if active != 0 {
            let activity = activePlan?.activity
            let animationOver = !holding && !returning && animation >= 0 && frame >= animations[animation].frames.count
            let waitsForActivity = activity != nil && activityBegun && !activityDone
            // A deadline at or before the processed time is pending work (a request started by a call that did not run the pump: a
            // cancellation or stop), unless the pump stopped there because the activity has not finished yet.
            if deadline > clock || (!holding && !(animationOver && waitsForActivity)) { least(deadline) }
            if waitsForActivity {
                let heldAndWaiting = !holding && !returning && !released && activePlan!.holdUntilActivityDone && animation >= 0
                    && frame < animations[animation].frames.count
                if holding || animationOver || heldAndWaiting { least(activity!.nextDue()) }
            }
        } else if !queue.isEmpty { least(clock) } // a queued request starts at the processed time
        else if let idleDue = idle?.due(idleSince: idleSince) { least(max(idleDue, max(idleSince, lastEmitted))) }
        return due
    }
}
