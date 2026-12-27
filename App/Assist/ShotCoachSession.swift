import SwiftUI

/// AI 构图 on the viewfinder. It needs no button press and asks the person to do nothing: while it is on (the
/// default; a chip in the header turns it off), it reads each frame, finds the thing most worth shooting (people
/// first, then a clear subject, the street's lines, the horizon), and frames it by itself: it zooms in, moves the
/// picture so that thing sits on its composition point, and turns it level. The viewfinder glides to that
/// framing, and the photo is cropped the same way. Once the framing holds, a light tap says it is ready and the
/// camera's focus, exposure and colour are set for it. The person only presses the shutter. A tap on the
/// viewfinder says "this one" instead.
@MainActor
final class ShotCoachSession: ObservableObject {
    enum State: Equatable {
        /// Turned off by the person.
        case off
        /// Looking for something worth shooting (an empty wall, the sky alone, the phone moving fast).
        case reading
        /// Gliding to a new framing.
        case framing
        /// Framed: shoot now.
        case locked
    }

    static let enabledKey = "aiComposeEnabled"

    @Published private(set) var state: State
    /// What it reads in the frame.
    @Published private(set) var advice: CoachAdvice?
    /// The window of the camera frame the viewfinder shows and the photo keeps.
    @Published private(set) var framing = Framing.identity
    /// What that framing changed, for the line under the viewfinder.
    @Published private(set) var change = FramingChange()
    /// What it decided the picture is of.
    @Published private(set) var intent: ShotIntent?
    /// Camera settings applied when it locked, for the line under the viewfinder.
    @Published private(set) var appliedNotes: [CameraNote] = []
    /// The look to give the photo taken now; nil until it has locked once.
    @Published private(set) var appliedLook: ToneLook?
    /// Counts up each time it locks, for a light tap of the phone.
    @Published private(set) var lockedCount = 0
    /// Right after AI 构图 has adjusted a new scene: the viewfinder shows the original for a moment, then turns back
    /// to the adjusted picture, so the difference is seen without having to know about holding the viewfinder.
    @Published private(set) var revealing = false
    private var reveal: Task<Void, Never>?
    /// The step of the adjustment being shown, while AI 构图 adjusts in front of the person.
    @Published private(set) var step: AdjustStep?
    /// The steps of the adjustment being shown, in order.
    @Published private(set) var steps: [AdjustStep] = []
    /// What it found, in the camera frame, shown while it says so.
    @Published private(set) var found: CGRect?
    /// The colour and contrast shown on the live picture, so the person sees the look the photo will get.
    @Published private(set) var liveLook = ToneLook.none

    /// Set by the camera screen.
    var applyCamera: (CameraPlan) async -> Void = { _ in }
    var resetCamera: () async -> Void = {}

    /// What the person tapped: that is what they are shooting, until it leaves the frame.
    private var subject: CGPoint?
    private var subjectLost = 0
    private var intentCandidate: ShotIntent?
    private var intentVotes = 0
    /// A framing that differs from the shown one and must hold before the viewfinder moves to it.
    private var candidate: (framing: Framing, change: FramingChange, since: Date)?
    private var stableSince = Date()
    private var lostSince: Date?
    private var applying: Task<Void, Never>?
    /// The adjustment being shown step by step; new framings wait until it is over.
    private var show: Task<Void, Never>?
    /// The latest goal while a show runs.
    private var latest: (framing: Framing, change: FramingChange, advice: CoachAdvice)?
    /// Shows the whole adjustment the next time it frames: on a fresh visit and when the subject changes.
    private var wantsShow = true
    /// The phone's tilt now, as the angle that levels it. The viewfinder follows it at once, without the hold
    /// that framing waits for: a turn measured a moment ago, while the phone was still being raised, would
    /// tilt a picture that is held straight by the time the shutter is pressed.
    private var levelNow = 0.0
    /// Whether levelling is on screen, so the turn follows the phone from now on.
    private var levelling = false

    /// A new framing must hold this long before the viewfinder moves, so it never chases every wobble.
    static let settleNew: TimeInterval = 0.5
    /// How long a framing must hold to lock.
    static let lockAfter: TimeInterval = 0.8
    /// How long nothing worth shooting must be seen before the viewfinder goes back to the whole frame.
    static let letGoAfter: TimeInterval = 1.5

    init(defaults: UserDefaults = .standard) {
        let enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        state = enabled ? .reading : .off
    }

    var isOn: Bool { state != .off }
    /// The framing to show and crop to: the whole frame when AI 构图 is off.
    var shownFraming: Framing { isOn ? framing : .identity }

    /// Turns AI 构图 on or off; the choice is remembered.
    func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: Self.enabledKey)
        guard on != isOn else { return }
        applying?.cancel()
        withAnimation(Motion.settle) {
            state = on ? .reading : .off
            reset()
        }
        if !on { Task { await resetCamera() } }
    }

    /// A fresh visit to the camera.
    func restart() {
        applying?.cancel()
        reset()
        if isOn { state = .reading }
    }

    /// The person tapped the viewfinder at `point` (0...1 of the viewfinder): that is what they want.
    func pick(_ point: CGPoint) {
        guard isOn else { return }
        let inFrame = framing.framePoint(fromView: point)
        subject = inFrame
        subjectLost = 0
        switchIntent(.subject(inFrame))
    }

    func receive(_ reading: SceneReading) {
        guard isOn else { return }
        levelNow = AutoFramer.levelAngle(for: reading)
        if levelling, abs(framing.angle - levelNow) >= 0.6 {
            withAnimation(.easeOut(duration: 0.25)) { framing = framing.levelled(levelNow) }
            if change.levelled != nil || levelNow != 0 {
                withAnimation(Motion.settle) { change.levelled = levelNow == 0 ? nil : abs(levelNow) }
            }
        }
        let now = Date()
        // What is being shot: the tapped thing, else the best guess, which must win three frames in a row.
        if let point = subject {
            let found = reading.subjects.contains { $0.insetBy(dx: -0.05, dy: -0.05).contains(point) }
                || reading.people.contains { $0.body.contains(point) }
            subjectLost = found ? 0 : subjectLost + 1
            if subjectLost > 12 { subject = nil }
        }
        if subject == nil, let guess = ShotCoach.intents(for: reading).first {
            if intent == nil {
                switchIntent(guess)
            } else if !Self.sameKind(guess, intent) {
                intentVotes = Self.sameKind(guess, intentCandidate) ? intentVotes + 1 : 1
                intentCandidate = guess
                if intentVotes >= 3 { switchIntent(guess) }
            } else {
                intentVotes = 0
                intent = guess
            }
        }
        guard let intent else { return }

        let next = ShotCoach.advise(reading, intent: intent)
        advice = next
        if next.lost {
            // Nothing to frame for a while: back to the whole picture, still ready to shoot.
            if lostSince == nil { lostSince = now }
            if let since = lostSince, now.timeIntervalSince(since) >= Self.letGoAfter, state != .reading {
                cancelShow()
                wantsShow = true
                candidate = nil
                withAnimation(Self.glide) {
                    framing = Framing(angle: framing.angle)
                    change = FramingChange()
                    state = .reading
                }
            }
            return
        }
        lostSince = nil

        let (goal, goalChange) = AutoFramer.framing(for: next, reading: reading)
        if show != nil {
            latest = (goal, goalChange, next)
            return
        }
        if wantsShow {
            wantsShow = false
            present(goal: goal, change: goalChange, advice: next, found: AutoFramer.subjectBox(advice: next, reading: reading))
            return
        }
        if goal.isClose(to: framing) {
            candidate = nil
            if state == .reading || (state == .framing && change != goalChange) {
                withAnimation(Motion.settle) { change = goalChange }
            }
            if state == .reading {
                withAnimation(Motion.settle) { state = .framing }
                stableSince = now
            }
        } else if let held = candidate, held.framing.isClose(to: goal) {
            if now.timeIntervalSince(held.since) >= (state == .reading ? 0.2 : Self.settleNew) {
                withAnimation(Self.glide) {
                    framing = goal
                    change = goalChange
                    state = .framing
                }
                levelling = true
                candidate = nil
                stableSince = now
            }
        } else {
            candidate = (goal, goalChange, now)
        }

        if state == .framing, now.timeIntervalSince(stableSince) >= Self.lockAfter {
            lock(next)
        }
    }

    /// How the viewfinder moves to a new framing: slow enough to see, quick enough not to wait for.
    static let glide = Animation.easeInOut(duration: 0.7)

    /// How long each step of the adjustment stays on screen.
    static let stepTime: Duration = .milliseconds(1100)

    /// Adjusts in front of the person, one step at a time, each one named and drawn: what it found, levelling,
    /// framing, focus, exposure, colour. Then it is ready.
    private func present(goal: Framing, change goalChange: FramingChange, advice: CoachAdvice, found box: CGRect?) {
        guard let intent else { return }
        let plan = advice.camera
        var list: [AdjustStep] = [.found(intent)]
        if goalChange.levelled != nil { list.append(.level(goal.angle)) }
        if goalChange.zoom != nil || goalChange.placed != nil || !goal.isClose(to: .identity) {
            list.append(.frame(zoom: goalChange.zoom, recipe: goalChange.placed ?? advice.recipe))
        }
        if let point = plan.focusPoint { list.append(.focus(point, plan.notes.first { $0.kind == .focus })) }
        if plan.exposureBias != 0 { list.append(.exposure(plan.exposureBias, plan.notes.first { $0.kind == .exposure })) }
        let colourKinds: [CameraNote.Kind] = [.whiteBalance, .contrast, .colour, .shadows]
        let colourNotes = plan.notes.filter { colourKinds.contains($0.kind) }
        if !colourNotes.isEmpty || !plan.look.isNone { list.append(.colour(colourNotes)) }

        applying?.cancel()
        withAnimation(Motion.settle) {
            state = .framing
            steps = list
            change = FramingChange()
            appliedNotes = []
        }
        // The camera is set one part at a time, as each step shows it: focus, then exposure, then colour.
        var focusOnly = plan
        focusOnly.exposureBias = 0
        focusOnly.whiteBalanceKelvin = nil
        var withExposure = plan
        withExposure.whiteBalanceKelvin = nil
        show = Task { [weak self] in
            guard let self else { return }
            var cameraSet = false
            for item in list {
                guard !Task.isCancelled else { return }
                withAnimation(Motion.settle) { self.step = item }
                switch item {
                case .found:
                    withAnimation(Motion.settle) { self.found = box }
                case .level:
                    let fit = AutoFramer.fitTurn(angle: self.levelNow)
                    withAnimation(Self.glide) { self.framing = Framing(scale: min(self.framing.scale, fit), angle: self.levelNow) }
                    withAnimation(Motion.settle) { self.change.levelled = self.levelNow == 0 ? nil : abs(self.levelNow) }
                    self.levelling = true
                case .frame:
                    withAnimation(Self.glide) { self.framing = goal.levelled(self.levelNow) }
                    self.levelling = true
                    withAnimation(Motion.settle) {
                        self.change.zoom = goalChange.zoom
                        self.change.placed = goalChange.placed
                    }
                case .focus:
                    self.applying = Task { await self.applyCamera(focusOnly) }
                    withAnimation(Motion.settle) { self.appliedNotes = plan.notes.filter { $0.kind == .focus } }
                case .exposure:
                    self.applying = Task { await self.applyCamera(withExposure) }
                    withAnimation(Motion.settle) { self.appliedNotes = plan.notes.filter { $0.kind == .focus || $0.kind == .exposure } }
                case .colour:
                    self.applying = Task { await self.applyCamera(plan) }
                    cameraSet = true
                    withAnimation(.easeInOut(duration: 0.8)) { self.liveLook = plan.look }
                    withAnimation(Motion.settle) { self.appliedNotes = plan.notes }
                }
                if case .found = item {} else { withAnimation(Motion.settle) { self.found = nil } }
                try? await Task.sleep(for: Self.stepTime)
            }
            guard !Task.isCancelled else { return }
            if !cameraSet { self.applying = Task { await self.applyCamera(plan) } }
            withAnimation(Self.glide) { self.framing = goal.levelled(self.levelNow) }
            self.levelling = true
            var ended = goalChange
            ended.levelled = self.levelNow == 0 ? nil : abs(self.levelNow)
            withAnimation(Motion.settle) {
                self.found = nil
                self.step = nil
                self.steps = []
                self.change = ended
                self.appliedNotes = plan.notes
                self.liveLook = plan.look
                self.state = .locked
            }
            self.appliedLook = plan.look
            self.lockedCount += 1
            self.stableSince = Date()
            self.show = nil
            self.latest = nil
            self.revealBeforeAndAfter()
        }
    }

    /// Framed: a light tap, then focus, exposure and colour for this picture.
    private func lock(_ advice: CoachAdvice) {
        withAnimation(Motion.settle) { state = .locked }
        lockedCount += 1
        let plan = advice.camera
        appliedLook = plan.look
        withAnimation(Motion.settle) {
            appliedNotes = plan.notes
            liveLook = plan.look
        }
        applying?.cancel()
        applying = Task { await applyCamera(plan) }
    }

    private func switchIntent(_ new: ShotIntent) {
        let changed = !Self.sameKind(new, intent) || new != intent
        intent = new
        intentCandidate = nil
        intentVotes = 0
        guard changed else { return }
        cancelShow()
        wantsShow = true
        candidate = nil
        advice = nil
        if state == .locked { withAnimation(Motion.settle) { state = .framing } }
        stableSince = Date()
    }

    /// Before and after, once per new scene: the original for a moment, then the adjusted picture again.
    private func revealBeforeAndAfter() {
        reveal?.cancel()
        reveal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, self.state == .locked else { return }
            self.revealing = true
            try? await Task.sleep(for: .milliseconds(900))
            self.revealing = false
        }
    }

    private func cancelShow() {
        reveal?.cancel()
        reveal = nil
        revealing = false
        show?.cancel()
        show = nil
        latest = nil
        step = nil
        steps = []
        found = nil
    }

    private func reset() {
        cancelShow()
        wantsShow = true
        liveLook = .none
        subject = nil
        subjectLost = 0
        intent = nil
        intentCandidate = nil
        intentVotes = 0
        advice = nil
        candidate = nil
        lostSince = nil
        levelling = false
        levelNow = 0
        framing = .identity
        change = FramingChange()
        appliedNotes = []
        appliedLook = nil
    }

    static func sameKind(_ a: ShotIntent, _ b: ShotIntent?) -> Bool {
        switch (a, b) {
        case (.person, .some(.person)), (.group, .some(.group)), (.scenery, .some(.scenery)), (.street, .some(.street)),
             (.subject, .some(.subject)):
            return true
        default:
            return false
        }
    }
}

/// One step of AI 构图's adjustment, shown on the viewfinder as it happens.
enum AdjustStep: Equatable {
    /// What it decided the picture is of.
    case found(ShotIntent)
    /// Turned level by this many degrees.
    case level(Double)
    /// Zoomed in and placed by a composition rule.
    case frame(zoom: Double?, recipe: CompositionRecipe?)
    /// Focused here, in the camera frame.
    case focus(CGPoint, CameraNote?)
    /// Exposure changed by this many EV.
    case exposure(Double, CameraNote?)
    /// Colour temperature, contrast and colour.
    case colour([CameraNote])

    /// 0...5, the order of the steps.
    var stage: Int {
        switch self {
        case .found: return 0
        case .level: return 1
        case .frame: return 2
        case .focus: return 3
        case .exposure: return 4
        case .colour: return 5
        }
    }
}
