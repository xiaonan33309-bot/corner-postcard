import Foundation

// AI 构图's framing rules: from what is in the frame and what is being shot, which composition fits, where the
// main thing should go, and how to set the camera for it. AutoFramer turns this into the window the photo keeps.
// Everything here is plain arithmetic on a SceneReading, so it runs the same in tests.

/// What the picture is of. AI 构图 picks it from the frame, or the person taps a thing.
enum ShotIntent: Hashable {
    /// One person; `framing` is how much of them.
    case person(PersonFraming)
    /// Two or more people together.
    case group
    /// A view: sky, sea, mountains, a skyline.
    case scenery
    /// A street, path, bridge or building with strong lines.
    case street
    /// A thing the person tapped, such as a cat, a sign or a tower.
    case subject(CGPoint)
}

extension PersonFraming: Hashable {}

/// The composition AI 构图 frames by, named for people.
enum CompositionRecipe: Equatable {
    case thirds
    case leadRoom
    case centred
    case vanishingCentre
    case vanishingThird
    case skyTwoThirds
    case groundTwoThirds
    case groupCentred
    /// No lines or horizon to go by: the framing the trained view model learned from award-winning photos.
    case learned
}

/// A colour and contrast adjustment for the photo: strong enough to see at a glance next to the original (the
/// change must be felt), still believable.
struct ToneLook: Codable, Hashable {
    /// -1...1 as CIColorControls takes it, 0 = unchanged.
    var contrast = 0.0
    /// Vibrance: colour that leaves skin and already-strong colours alone.
    var vibrance = 0.0
    /// Lifts the shadows, 0...1.
    var shadows = 0.0
    /// Brings back bright sky and windows, 0...1.
    var highlights = 0.0
    static let none = ToneLook()
    var isNone: Bool { self == .none }
}

/// One camera adjustment AI 构图 makes once the picture is framed, with its reason.
struct CameraNote: Equatable {
    enum Kind: String, Equatable { case focus, exposure, whiteBalance, contrast, colour, shadows }
    enum Reason: Equatable {
        case focusEyes, focusFaces, focusSubject, focusDistance
        case backlit, protectSky, nightMood
        case keepWarmLight
        case flatScene, crispLines, gentleSkin
        case richerSky, richerColour, naturalSkin
        case liftShadows
    }
    var kind: Kind
    var reason: Reason
    var value: Double = 0
}

struct CameraPlan: Equatable {
    var focusPoint: CGPoint?
    var exposurePoint: CGPoint?
    var exposureBias = 0.0
    var whiteBalanceKelvin: Double?
    var look = ToneLook.none
    var notes: [CameraNote] = []
}

/// How AI 构图 would frame this reading.
struct CoachAdvice: Equatable {
    var intent: ShotIntent
    var recipe: CompositionRecipe
    /// The thing being placed, and the point of the picture it should go to (0...1 of the frame, y down).
    var keyPoint: CGPoint?
    var target: CGPoint?
    var camera: CameraPlan
    /// The intent needs something that is not in the frame now, such as a person who walked out.
    var lost = false
}

enum ShotCoach {
    // MARK: What to shoot

    /// What the person probably wants to shoot, most likely first.
    static func intents(for reading: SceneReading) -> [ShotIntent] {
        var options: [ShotIntent] = []
        if reading.people.count >= 2 {
            options.append(.group)
        } else if let person = reading.mainPerson {
            let shown = person.framing
            options.append(.person(shown))
            for framing in [PersonFraming.fullBody, .halfBody, .closeUp] where framing != shown {
                options.append(.person(framing))
            }
        }
        let streety = reading.vanishingPoint != nil || reading.tags.contains(.architecture)
        if streety { options.append(.street) }
        options.append(.scenery)
        if !streety { options.append(.street) }
        return options
    }

    // MARK: Advice

    /// Where the main thing goes for this intent, and the camera settings for it.
    static func advise(_ reading: SceneReading, intent: ShotIntent) -> CoachAdvice {
        var builder = Builder(reading: reading)
        switch intent {
        case let .person(framing): builder.person(framing)
        case .group: builder.group()
        case .scenery: builder.scenery()
        case .street: builder.street()
        case let .subject(point): builder.subject(at: point)
        }
        return CoachAdvice(intent: intent, recipe: builder.recipe, keyPoint: builder.keyPoint, target: builder.target,
                           camera: cameraPlan(for: reading, intent: intent, focus: builder.focus), lost: builder.lost)
    }

    /// Works out the recipe, the key point and its target, and where to focus.
    private struct Builder {
        let reading: SceneReading
        var recipe = CompositionRecipe.thirds
        var keyPoint: CGPoint?
        var target: CGPoint?
        var focus: (point: CGPoint, reason: CameraNote.Reason)?
        var lost = false

        mutating func aim(_ point: CGPoint, to goal: CGPoint) {
            keyPoint = point
            target = goal
        }

        // MARK: One person

        mutating func person(_ framing: PersonFraming) {
            guard let person = reading.mainPerson else { lost = true; return }
            let eyes = person.eyes ?? CGPoint(x: person.body.midX, y: person.body.minY + person.body.height * 0.08)
            focus = (eyes, .focusEyes)

            // Where the person goes: a third, with room in front of the face; a big close-up is centred.
            let gaze = person.gaze ?? 0
            let faceWidth = Double((person.face ?? person.head).width)
            var goal = eyes
            if framing == .closeUp && faceWidth > 0.34 {
                recipe = .centred
                goal.x = 0.5
            } else if abs(gaze) > 0.3 {
                recipe = .leadRoom
                goal.x = gaze > 0 ? 1.0 / 3.0 : 2.0 / 3.0
            } else {
                recipe = .thirds
                goal.x = eyes.x <= 0.5 ? 1.0 / 3.0 : 2.0 / 3.0
            }
            // Eyes on the upper third line, the first place anyone looks; a full-length figure keeps its height.
            let wholeFigure = framing == .fullBody && person.threeQuarter == nil
            goal.y = wholeFigure ? eyes.y : (framing == .closeUp ? 0.36 : 0.32)
            aim(eyes, to: goal)
        }

        // MARK: Several people

        mutating func group() {
            guard reading.people.count >= 2 else {
                if reading.people.count == 1 { person(reading.people[0].framing) } else { lost = true }
                return
            }
            recipe = .groupCentred
            let people = reading.people
            let union = people.dropFirst().reduce(people[0].body) { $0.union($1.body) }
            var eyeLine: Double?
            let faces = people.compactMap(\.eyes)
            if !faces.isEmpty {
                let line = faces.reduce(0) { $0 + Double($1.y) } / Double(faces.count)
                eyeLine = line
                focus = (CGPoint(x: faces.reduce(0) { $0 + Double($1.x) } / Double(faces.count), y: line), .focusFaces)
            }
            // Centred, left to right.
            let centre = CGPoint(x: union.midX, y: eyeLine ?? Double(union.midY))
            aim(centre, to: CGPoint(x: 0.5, y: centre.y))
        }

        // MARK: Views and streets

        mutating func scenery() {
            guard let y = reading.horizonY else {
                // No horizon: a main thing on a third, if there is one.
                if let subject = reading.subjects.first, Double(subject.width * subject.height) < 0.25 {
                    place(subject)
                } else {
                    learned()
                }
                return
            }
            // A sky worth looking at gets two thirds; otherwise the ground does.
            let skyFirst = reading.tags.contains(.sunset) || reading.tags.contains(.sky) || reading.tags.contains(.night)
            recipe = skyFirst ? .skyTwoThirds : .groundTwoThirds
            aim(CGPoint(x: 0.5, y: y), to: CGPoint(x: 0.5, y: skyFirst ? 2.0 / 3.0 : 1.0 / 3.0))
            focus = (CGPoint(x: 0.5, y: y), .focusDistance)
        }

        mutating func street() {
            guard let point = reading.vanishingPoint else {
                if let subject = reading.subjects.first, Double(subject.width * subject.height) < 0.25 {
                    place(subject)
                } else {
                    learned()
                }
                return
            }
            focus = (point, .focusDistance)
            // Lines on both sides in balance: put the point dead centre; otherwise on a third.
            let lines = reading.leadingLines
            let left = lines.filter { Double($0.top.x + $0.bottom.x) / 2 < Double(point.x) }.count
            let right = lines.count - left
            let balanced = lines.count >= 2 && min(left, right) * 2 >= max(left, right)
            recipe = balanced ? .vanishingCentre : .vanishingThird
            aim(point, to: CGPoint(x: balanced ? 0.5 : (point.x < 0.5 ? 1.0 / 3.0 : 2.0 / 3.0), y: point.y))
        }

        mutating func subject(at point: CGPoint) {
            let rect = reading.subjects.first { $0.insetBy(dx: -0.03, dy: -0.03).contains(point) }
                ?? CGRect(x: point.x - 0.08, y: point.y - 0.08, width: 0.16, height: 0.16)
            place(rect)
        }

        /// When there is no horizon, no vanishing point and no clear subject to go by: the window the trained view
        /// model picks (AutoFramer zooms to its size). Nothing when the model keeps the whole frame or is not installed.
        mutating func learned() {
            guard let window = reading.learned, !window.isWholeFrame else { return }
            recipe = .learned
            // The chosen window's centre comes to the middle of the picture.
            aim(window.centre, to: CGPoint(x: 0.5, y: 0.5))
        }

        /// A thing on the nearest third point, or centred when it is big.
        mutating func place(_ rect: CGRect) {
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            focus = (centre, .focusSubject)
            if Double(rect.width * rect.height) > 0.3 {
                recipe = .centred
                aim(centre, to: CGPoint(x: 0.5, y: 0.5))
            } else {
                recipe = .thirds
                aim(centre, to: CGPoint(x: centre.x <= 0.5 ? 1.0 / 3.0 : 2.0 / 3.0, y: centre.y <= 0.5 ? 1.0 / 3.0 : 2.0 / 3.0))
            }
        }
    }

    // MARK: Camera settings

    /// Focus, exposure, white balance and a gentle look for this intent, each with its reason.
    static func cameraPlan(for reading: SceneReading, intent: ShotIntent,
                           focus: (point: CGPoint, reason: CameraNote.Reason)?) -> CameraPlan {
        var plan = CameraPlan()
        if let focus {
            plan.focusPoint = focus.point
            plan.notes.append(CameraNote(kind: .focus, reason: focus.reason))
        }
        let stats = reading.luminance
        let mean = stats.mean
        let night = reading.tags.contains(.night) || mean < 0.16
        let people: Bool = {
            switch intent {
            case .person, .group: return true
            default: return false
            }
        }()

        // Exposure: a dark face against a bright background, a sky about to blow out, or night kept dark.
        var backlit = false
        if people, let face = reading.mainPerson.map({ $0.face ?? $0.head }) {
            let faceLuma = stats.mean(in: face)
            if faceLuma < 0.36 && mean - faceLuma > 0.1 {
                backlit = true
                let bias = (min(1.3, max(0.3, 2.2 * log2(0.48 / max(faceLuma, 0.05)))) * 3).rounded() / 3
                plan.exposureBias = bias
                plan.exposurePoint = CGPoint(x: face.midX, y: face.midY)
                plan.notes.append(CameraNote(kind: .exposure, reason: .backlit, value: bias))
            }
        }
        if !backlit {
            if night {
                plan.exposureBias = -0.3
                plan.notes.append(CameraNote(kind: .exposure, reason: .nightMood, value: -0.3))
            } else if stats.clippedHighlights() > 0.04 {
                var bias = -1.0
                for candidate in [-0.3, -0.7, -1.0] where stats.clippedHighlights(afterEV: candidate) < 0.012 {
                    bias = candidate
                    break
                }
                plan.exposureBias = bias
                plan.notes.append(CameraNote(kind: .exposure, reason: .protectSky, value: bias))
            }
        }

        if reading.tags.contains(.sunset) {
            plan.whiteBalanceKelvin = 6200
            plan.notes.append(CameraNote(kind: .whiteBalance, reason: .keepWarmLight, value: 6200))
        }

        // The look: crisp and rich for lines and views, faces brighter and fresh, night deep but not grey. About twice
        // the old strengths, which people could not tell from the original.
        var look = ToneLook()
        let spread = stats.spread
        switch intent {
        case .person, .group:
            look.contrast = 0.08
            look.vibrance = 0.18
            look.shadows = 0.18
            plan.notes.append(CameraNote(kind: .contrast, reason: .gentleSkin, value: look.contrast))
            plan.notes.append(CameraNote(kind: .colour, reason: .naturalSkin, value: look.vibrance))
        case .scenery:
            look.contrast = spread < 0.45 ? 0.26 : 0.16
            look.vibrance = 0.42
            plan.notes.append(CameraNote(kind: .contrast, reason: spread < 0.45 ? .flatScene : .crispLines, value: look.contrast))
            plan.notes.append(CameraNote(kind: .colour, reason: reading.tags.contains(.sky) || reading.tags.contains(.sunset) ? .richerSky : .richerColour,
                                         value: look.vibrance))
        case .street, .subject:
            look.contrast = spread < 0.45 ? 0.22 : 0.14
            look.vibrance = 0.28
            plan.notes.append(CameraNote(kind: .contrast, reason: spread < 0.45 ? .flatScene : .crispLines, value: look.contrast))
            plan.notes.append(CameraNote(kind: .colour, reason: .richerColour, value: look.vibrance))
        }
        if night {
            look.contrast = min(look.contrast, 0.1)
            look.vibrance = min(look.vibrance, 0.2)
            look.shadows = max(look.shadows, 0.15)
        }
        // A bright sky or window keeps its colour instead of turning white.
        if !night, stats.clippedHighlights() > 0.02 { look.highlights = 0.35 }
        if backlit {
            look.shadows = 0.4
            plan.notes.append(CameraNote(kind: .shadows, reason: .liftShadows, value: look.shadows))
        }
        plan.look = look
        return plan
    }
}
