#if DEBUG
import Foundation
import XCTest
#if canImport(UIKit)
@testable import StreetRoam
#else
@testable import Coach
#endif

final class ShotCoachTests: XCTestCase {
    private let coach = ShotCoach.self

    /// A standing person, eyes at `eyesX`, head top at `top`, feet at `feet` (nil = out of frame).
    private func person(eyesX: Double = 0.5, top: Double = 0.12, feet: Double? = 0.9, gaze: Double? = nil) -> PersonReading {
        let height = (feet ?? 1.15) - top
        let face = CGRect(x: eyesX - 0.04, y: top + 0.02, width: 0.08, height: height * 0.11)
        var joints: [BodyJoint: CGPoint] = [
            .leftEye: CGPoint(x: eyesX - 0.015, y: face.minY + face.height * 0.4),
            .rightEye: CGPoint(x: eyesX + 0.015, y: face.minY + face.height * 0.4),
            .leftShoulder: CGPoint(x: eyesX - 0.07, y: top + height * 0.2),
            .rightShoulder: CGPoint(x: eyesX + 0.07, y: top + height * 0.2),
            .leftHip: CGPoint(x: eyesX - 0.05, y: top + height * 0.52),
            .rightHip: CGPoint(x: eyesX + 0.05, y: top + height * 0.52),
            .leftKnee: CGPoint(x: eyesX - 0.05, y: top + height * 0.75),
            .rightKnee: CGPoint(x: eyesX + 0.05, y: top + height * 0.75),
        ]
        if let feet {
            joints[.leftAnkle] = CGPoint(x: eyesX - 0.05, y: feet - height * 0.03)
            joints[.rightAnkle] = CGPoint(x: eyesX + 0.05, y: feet - height * 0.03)
        }
        let body = CGRect(x: eyesX - 0.1, y: top, width: 0.2, height: min(1, feet ?? 1) - top)
        return PersonReading(body: body, face: face, joints: joints, gaze: gaze)
    }

    private func level(_ reading: SceneReading) -> SceneReading {
        var reading = reading
        reading.roll = 0
        return reading
    }

    func testPersonLookingRightGetsRoomInFront() {
        let reading = level(SceneReading(people: [person(eyesX: 0.5, gaze: 0.8)]))
        let advice = coach.advise(reading, intent: .person(.fullBody))
        XCTAssertEqual(advice.recipe, .leadRoom)
        XCTAssertEqual(Double(advice.keyPoint?.x ?? 0), 0.5, accuracy: 0.001)
        XCTAssertEqual(Double(advice.target?.x ?? 0), 1.0 / 3.0, accuracy: 0.001)
    }

    func testPersonIsFocusedOnTheEyes() {
        let reading = level(SceneReading(people: [person(eyesX: 1.0 / 3.0, gaze: 0.8)]))
        let advice = coach.advise(reading, intent: .person(.fullBody))
        XCTAssertEqual(advice.camera.notes.first?.reason, .focusEyes)
        XCTAssertEqual(Double(advice.camera.focusPoint?.x ?? 0), 1.0 / 3.0, accuracy: 0.001)
    }

    func testGroupIsCentred() {
        let people = [person(eyesX: 0.2, top: 0.3, feet: nil), person(eyesX: 0.45, top: 0.3, feet: nil),
                      person(eyesX: 0.7, top: 0.3, feet: nil), person(eyesX: 0.93, top: 0.3, feet: nil)]
        let reading = level(SceneReading(people: people))
        XCTAssertEqual(ShotCoach.intents(for: reading).first, .group)
        let advice = coach.advise(reading, intent: .group)
        XCTAssertEqual(advice.recipe, .groupCentred)
        XCTAssertEqual(Double(advice.target?.x ?? 0), 0.5, accuracy: 0.001)
        XCTAssertEqual(advice.camera.notes.first?.reason, .focusFaces)
    }

    func testSunsetHorizonInTheMiddleGoesToTheLowerThird() {
        var reading = level(SceneReading(horizonTilt: 0, horizonY: 0.5, tags: [.sunset, .sky]))
        reading.roll = 0
        let advice = coach.advise(reading, intent: .scenery)
        XCTAssertEqual(advice.recipe, .skyTwoThirds)
        XCTAssertEqual(Double(advice.target?.y ?? 0), 2.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(advice.camera.whiteBalanceKelvin, 6200)
        XCTAssertGreaterThan(advice.camera.look.vibrance, 0.1)
    }

    func testSceneryLookIsStrongEnoughToSee() {
        // The adjusted picture must look clearly better than the original, not barely different.
        let look = coach.advise(level(SceneReading(horizonTilt: 0, horizonY: 0.5, tags: [.sky])), intent: .scenery).camera.look
        XCTAssertGreaterThanOrEqual(look.contrast, 0.15)
        XCTAssertGreaterThanOrEqual(look.vibrance, 0.4)
    }

    func testBlownSkyKeepsItsColour() {
        var stats = LuminanceStats()
        stats.histogram = Array(repeating: 0, count: LuminanceStats.bins)
        stats.histogram[LuminanceStats.bins / 2] = 0.9
        stats.histogram[LuminanceStats.bins - 1] = 0.1
        let reading = level(SceneReading(horizonTilt: 0, horizonY: 0.5, tags: [.sky], luminance: stats))
        XCTAssertGreaterThan(coach.advise(reading, intent: .scenery).camera.look.highlights, 0)
    }

    func testBacklitFaceIsBrightenedAndShadowsLifted() {
        var stats = LuminanceStats()
        stats.grid = Array(repeating: 0.85, count: LuminanceStats.columns * LuminanceStats.rows)
        let face = person(eyesX: 1.0 / 3.0, gaze: 0.8)
        for row in 0 ..< LuminanceStats.rows {
            for column in 0 ..< LuminanceStats.columns {
                let cell = CGRect(x: Double(column) / 9, y: Double(row) / 12, width: 1.0 / 9, height: 1.0 / 12)
                if cell.intersects(face.face!) { stats.grid[row * LuminanceStats.columns + column] = 0.15 }
            }
        }
        stats.histogram = Array(repeating: 0, count: LuminanceStats.bins)
        stats.histogram[27] = 1
        let reading = level(SceneReading(people: [face], luminance: stats))
        let plan = coach.advise(reading, intent: .person(.fullBody)).camera
        XCTAssertGreaterThan(plan.exposureBias, 0.3)
        XCTAssertGreaterThan(plan.look.shadows, 0)
        XCTAssertTrue(plan.notes.contains { $0.reason == .backlit })
    }

    func testLinesAndVanishingPointAreFoundInAStreet() {
        // A grey street: two dark kerbs and two rooflines meeting at (0.5, 0.4), drawn into a 120 x 160 picture.
        let width = 120, height = 160
        var pixels = [UInt8](repeating: 170, count: width * height)
        let vp = (60.0, 64.0)
        for start in [(0.0, 160.0), (120.0, 160.0), (0.0, 0.0), (120.0, 10.0)] {
            for step in 0 ... 400 {
                let t = Double(step) / 400 * 0.85
                let x = start.0 + (vp.0 - start.0) * t, y = start.1 + (vp.1 - start.1) * t
                for d in -1 ... 1 {
                    let xi = Int(x.rounded()) + d, yi = Int(y.rounded())
                    if xi >= 0, xi < width, yi >= 0, yi < height { pixels[yi * width + xi] = 30 }
                }
            }
        }
        let lines = LineFinder.lines(in: pixels, width: width, height: height)
        XCTAssertGreaterThanOrEqual(lines.count, 4)
        let point = LineFinder.vanishingPoint(of: lines)
        XCTAssertNotNil(point)
        XCTAssertEqual(Double(point?.x ?? 0), 0.5, accuracy: 0.05)
        XCTAssertEqual(Double(point?.y ?? 0), 0.4, accuracy: 0.05)
    }

    func testStreetWithBalancedLinesPutsTheVanishingPointInTheMiddle() {
        var reading = level(SceneReading())
        let vp = CGPoint(x: 0.62, y: 0.45)
        reading.lines = [LineSegment(a: CGPoint(x: 0, y: 1), b: vp), LineSegment(a: CGPoint(x: 1, y: 1), b: vp),
                         LineSegment(a: CGPoint(x: 0, y: 0.05), b: vp), LineSegment(a: CGPoint(x: 1, y: 0.1), b: vp)]
        reading.vanishingPoint = vp
        let advice = coach.advise(reading, intent: .street)
        XCTAssertEqual(advice.recipe, .vanishingCentre)
        XCTAssertEqual(Double(advice.target?.x ?? 0), 0.5, accuracy: 0.001)
        XCTAssertEqual(reading.leadingLines.count, 4)
        XCTAssertEqual(ShotCoach.intents(for: reading).first, .street)
    }

    func testIntentsFollowWhatIsInFrame() {
        let one = SceneReading(people: [person()])
        XCTAssertEqual(ShotCoach.intents(for: one).first, .person(.fullBody))
        XCTAssertTrue(ShotCoach.intents(for: one).contains(.scenery))
        XCTAssertEqual(ShotCoach.intents(for: SceneReading(tags: [.sky])).first, .scenery)
    }

    func testLostPersonIsReportedNotGuessed() {
        let advice = coach.advise(SceneReading(), intent: .person(.halfBody))
        XCTAssertTrue(advice.lost)
        XCTAssertNil(advice.keyPoint)
    }

    func testLearnedWindowGuidesWhenNothingElseToGoBy() {
        // A street with no lines and no subject: the trained model picks the window up and to the right.
        var reading = level(SceneReading())
        reading.learned = LearnedWindow(centre: CGPoint(x: 0.6, y: 0.4), scale: 0.8)
        let advice = coach.advise(reading, intent: .street)
        XCTAssertEqual(advice.recipe, .learned)
        XCTAssertEqual(advice.keyPoint, CGPoint(x: 0.6, y: 0.4))
        XCTAssertEqual(advice.target, CGPoint(x: 0.5, y: 0.5))
        // The viewfinder becomes exactly that window.
        let (framing, change) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertEqual(framing.scale, 0.8, accuracy: 0.001)
        XCTAssertEqual(Double(framing.centre.x), 0.6, accuracy: 0.001)
        XCTAssertEqual(Double(framing.centre.y), 0.4, accuracy: 0.001)
        XCTAssertEqual(change.zoom ?? 0, 1.25, accuracy: 0.001)
    }

    func testLearnedCentredZoomWindowZoomsWithoutMoving() {
        var reading = level(SceneReading())
        reading.learned = LearnedWindow(centre: CGPoint(x: 0.5, y: 0.5), scale: 0.64)
        let advice = coach.advise(reading, intent: .scenery)
        let (framing, _) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertEqual(framing.scale, 0.64, accuracy: 0.001)
        XCTAssertEqual(Double(framing.centre.x), 0.5, accuracy: 0.001)
    }

    func testLearnedWholeFrameKeepsThePicture() {
        var reading = level(SceneReading(tags: [.landscape]))
        reading.learned = LearnedWindow(centre: CGPoint(x: 0.5, y: 0.5), scale: 1)
        let advice = coach.advise(reading, intent: .scenery)
        XCTAssertNil(advice.keyPoint)
        XCTAssertTrue(AutoFramer.framing(for: advice, reading: reading).0.isIdentity)
    }

    func testRulesWinOverTheModelWhenThereIsAHorizon() {
        var reading = level(SceneReading(horizonTilt: 0, horizonY: 0.5, tags: [.sky]))
        reading.learned = LearnedWindow(centre: CGPoint(x: 0.32, y: 0.32), scale: 0.64)
        XCTAssertNotEqual(coach.advise(reading, intent: .scenery).recipe, .learned)
    }

    func testLearnedWindowReadsTheModelsScores() {
        XCTAssertEqual(LearnedWindow.candidates.count, 33)
        XCTAssertEqual(LearnedWindow.candidates[4].x, 0.6, accuracy: 1e-9)
        XCTAssertEqual(LearnedWindow.candidates[4].y, 0.4, accuracy: 1e-9)
        XCTAssertEqual(LearnedWindow.candidates[32].x, 0.68, accuracy: 1e-9)
        var scores = [Double](repeating: 0.01, count: 33)
        scores[17] = 0.5
        let window = LearnedWindow(scores: scores)
        XCTAssertEqual(window?.scale, 0.64)
        XCTAssertEqual(Double(window?.centre.x ?? 0), 0.32, accuracy: 1e-9)
        XCTAssertEqual(window?.confidence, 0.5)
        XCTAssertNil(LearnedWindow(scores: [1, 0]))
    }

    // MARK: Automatic framing

    func testAutoFramingPutsThePersonOnAThirdByZoomingIn() {
        let reading = level(SceneReading(people: [person(eyesX: 0.5, top: 0.3, feet: 0.8)]))
        let advice = coach.advise(reading, intent: .person(.fullBody))
        let (framing, change) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertLessThan(framing.scale, 0.97)
        XCTAssertNotNil(change.zoom)
        if let key = advice.keyPoint, let target = advice.target {
            XCTAssertEqual(framing.place(key).x, target.x, accuracy: 0.03)
        }
        // Half the frame high, so a three-quarter shot: head to knees stays in the picture.
        let kept = reading.people[0].threeQuarter ?? reading.people[0].body
        XCTAssertTrue(AutoFramer.contains(centre: framing.centre, scale: framing.scale, box: kept))
    }

    func testAutoFramingLevelsATiltedPhone() {
        var reading = level(SceneReading())
        reading.roll = 3
        let advice = coach.advise(reading, intent: .scenery)
        let (framing, change) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertEqual(framing.angle, 3, accuracy: 0.01)
        XCTAssertEqual(change.levelled ?? 0, 3, accuracy: 0.01)
        XCTAssertLessThan(framing.scale, 1)
    }

    func testPhoneHeldStraightIsNeverTurnedByAFalseHorizon() {
        // Indoors Vision reads mantels and shelves as a slightly sloping horizon; the phone itself is straight.
        var reading = SceneReading(horizonTilt: 4 * .pi / 180, horizonY: 0.3)
        reading.roll = 0
        let advice = coach.advise(reading, intent: .scenery)
        let (framing, change) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertEqual(framing.angle, 0, accuracy: 0.001)
        XCTAssertNil(change.levelled)
    }

    func testTiltedPhoneIsLevelledByItsOwnTiltNotTheHorizon() {
        var reading = SceneReading(horizonTilt: -2 * .pi / 180, horizonY: 0.5, tags: [.sky])
        reading.roll = 4
        XCTAssertEqual(AutoFramer.levelAngle(for: reading), 4, accuracy: 0.001)
        // Without motion data the horizon is the fallback.
        reading.roll = nil
        XCTAssertEqual(AutoFramer.levelAngle(for: reading), -2, accuracy: 0.001)
    }

    func testRelevellingKeepsTheWindowOnTheFrame() {
        let framing = Framing(centre: CGPoint(x: 0.3, y: 0.3), scale: 0.6, angle: 0)
        let turned = framing.levelled(8)
        XCTAssertEqual(turned.angle, 8)
        XCTAssertLessThanOrEqual(turned.scale, AutoFramer.fitTurn(angle: 8) + 1e-9)
        let fixed = AutoFramer.window(scale: turned.scale, angle: 8, key: turned.centre, target: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(fixed.x, turned.centre.x, accuracy: 1e-9)
        XCTAssertEqual(fixed.y, turned.centre.y, accuracy: 1e-9)
        XCTAssertEqual(turned.levelled(0).angle, 0)
    }

    func testSmallSeatedPersonGetsAThreeQuarterShot() {
        // A man alone at a diner table, head to shoes only half the frame high (a field case, AI 构图 on): before,
        // full-body framing kept his shoes in and zoomed about 1.1x, so the card looked untouched.
        let man = person(eyesX: 0.55, top: 0.38, feet: 0.9, gaze: 0.8)
        let reading = level(SceneReading(people: [man]))
        XCTAssertNotNil(man.threeQuarter)
        let advice = coach.advise(reading, intent: .person(.fullBody))
        let (framing, change) = AutoFramer.framing(for: advice, reading: reading)
        XCTAssertGreaterThan(framing.zoom, 1.3, "clearly closer")
        XCTAssertNotNil(change.zoom)
        // Head to knees stays in; the eyes sit high, not halfway down.
        XCTAssertTrue(AutoFramer.contains(centre: framing.centre, scale: framing.scale, box: man.threeQuarter!))
        if let eyes = man.eyes { XCTAssertLessThan(framing.place(eyes).y, 0.45) }
    }

    func testEveryFramedPersonFitsTheDefaultCardFront() {
        // The default front (风景印) shows about 81% of the picture's height: whoever is framed must fit in that, or
        // the card cuts their head or knees off.
        XCTAssertEqual(AutoFramer.cardShownHeight, 0.81, accuracy: 0.005)
        let cases: [(PersonReading, ShotIntent)] = [
            (person(eyesX: 0.55, top: 0.38, feet: 0.9, gaze: 0.8), .person(.fullBody)),
            (person(eyesX: 0.4, top: 0.3, feet: 0.95), .person(.halfBody)),
            (person(top: 0.1, feet: 0.92), .person(.fullBody)),
        ]
        for (one, intent) in cases {
            let reading = level(SceneReading(people: [one]))
            let advice = coach.advise(reading, intent: intent)
            let (framing, _) = AutoFramer.framing(for: advice, reading: reading)
            guard let box = AutoFramer.subjectBox(advice: advice, reading: reading), framing.scale < 0.99 else { continue }
            XCTAssertTrue(AutoFramer.fitsCard(scale: framing.scale, box: box.insetBy(dx: -0.02, dy: -0.02)), "\(intent)")
        }
    }

    func testBigFullFigureStaysWhole() {
        let tall = person(top: 0.1, feet: 0.92)
        XCTAssertNil(tall.threeQuarter)
        let reading = level(SceneReading(people: [tall]))
        let (framing, _) = AutoFramer.framing(for: coach.advise(reading, intent: .person(.fullBody)), reading: reading)
        XCTAssertTrue(AutoFramer.contains(centre: framing.centre, scale: framing.scale, box: tall.body) || framing.scale >= 0.99)
    }

    func testAutoFramingKeepsEveryoneInAGroup() {
        let people = [person(eyesX: 0.12, top: 0.25, feet: 0.85), person(eyesX: 0.75, top: 0.25, feet: 0.85)]
        let reading = level(SceneReading(people: people))
        let advice = coach.advise(reading, intent: .group)
        let (framing, _) = AutoFramer.framing(for: advice, reading: reading)
        let all = people.map(\.body).reduce(people[0].body) { $0.union($1) }
        XCTAssertTrue(AutoFramer.contains(centre: framing.centre, scale: framing.scale, box: all.insetBy(dx: -0.02, dy: -0.02))
                      || framing.scale >= 0.99)
    }

    func testAutoFramingNeverZoomsPastTheLimit() {
        let tiny = level(SceneReading(subjects: [CGRect(x: 0.45, y: 0.45, width: 0.02, height: 0.02)]))
        let advice = coach.advise(tiny, intent: .subject(CGPoint(x: 0.46, y: 0.46)))
        let (framing, _) = AutoFramer.framing(for: advice, reading: tiny)
        XCTAssertGreaterThanOrEqual(framing.scale, 1 / AutoFramer.maximumZoom - 0.001)
        XCTAssertGreaterThanOrEqual(framing.centre.x - framing.scale / 2, -0.001)
    }

    func testTapsOnTheViewfinderLandOnTheFrame() {
        let plain = Framing.identity
        XCTAssertEqual(plain.framePoint(fromView: CGPoint(x: 0.2, y: 0.7)).x, 0.2, accuracy: 0.0001)
        let zoomed = Framing(centre: CGPoint(x: 0.6, y: 0.4), scale: 0.5, angle: 0)
        let point = zoomed.framePoint(fromView: CGPoint(x: 1, y: 0))
        XCTAssertEqual(point.x, 0.85, accuracy: 0.0001)
        XCTAssertEqual(point.y, 0.15, accuracy: 0.0001)
        // Turned, the middle stays the middle.
        let turned = Framing(centre: CGPoint(x: 0.5, y: 0.5), scale: 0.8, angle: 4)
        XCTAssertEqual(turned.framePoint(fromView: CGPoint(x: 0.5, y: 0.5)).y, 0.5, accuracy: 0.0001)
    }

    func testTurnedWindowStaysInsideTheFrame() {
        let centre = AutoFramer.window(scale: 0.7, angle: 5, key: CGPoint(x: 0.95, y: 0.5), target: CGPoint(x: 0.66, y: 0.5))
        let s = sin(5 * Double.pi / 180), c = cos(5 * Double.pi / 180)
        XCTAssertLessThanOrEqual(Double(centre.x) + 0.35 * (c + s / AutoFramer.aspect), 1.0001)
    }
}
#endif
