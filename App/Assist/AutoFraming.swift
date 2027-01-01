import Foundation

/// The part of the camera frame that AI 构图 keeps: a window `scale` of the frame's width and height, centred
/// at `centre` (0...1, y down), turned `angle` degrees clockwise to level the picture. The viewfinder shows
/// exactly this window, and the photo is cropped to it, so what you see is what you get.
struct Framing: Equatable {
    var centre = CGPoint(x: 0.5, y: 0.5)
    var scale = 1.0
    var angle = 0.0

    static let identity = Framing()

    var zoom: Double { 1 / max(scale, 0.01) }
    var isIdentity: Bool { abs(scale - 1) < 0.01 && abs(angle) < 0.3 && abs(centre.x - 0.5) < 0.005 && abs(centre.y - 0.5) < 0.005 }

    /// Where a point of the frame lands in the window, 0...1 (ignoring the small turn).
    func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - centre.x) / scale + 0.5, y: (point.y - centre.y) / scale + 0.5)
    }

    /// The point of the camera frame (0...1) under a point of the viewfinder (0...1), for taps. The viewfinder
    /// has the frame's shape, `aspect` wide for 1 high.
    func framePoint(fromView point: CGPoint, aspect: Double = AutoFramer.aspect) -> CGPoint {
        // Out from the middle of the viewfinder, in units of the frame's height, turned back, then scaled.
        let dx = (Double(point.x) - 0.5) * aspect * scale, dy = (Double(point.y) - 0.5) * scale
        let radians = -angle * .pi / 180
        let rx = dx * cos(radians) - dy * sin(radians), ry = dx * sin(radians) + dy * cos(radians)
        return CGPoint(x: min(1, max(0, Double(centre.x) + rx / aspect)), y: min(1, max(0, Double(centre.y) + ry)))
    }

    /// The same window turned to `angle` instead, made small enough to stay on the frame.
    func levelled(_ angle: Double) -> Framing {
        let scale = min(scale, AutoFramer.fitTurn(angle: angle))
        let centre = AutoFramer.window(scale: scale, angle: angle, key: centre, target: CGPoint(x: 0.5, y: 0.5))
        return Framing(centre: centre, scale: scale, angle: angle)
    }

    /// Whether `other` is close enough that the viewfinder should not move for it.
    func isClose(to other: Framing) -> Bool {
        abs(centre.x - other.centre.x) < 0.025 && abs(centre.y - other.centre.y) < 0.025
            && abs(scale - other.scale) < 0.035 && abs(angle - other.angle) < 0.6
    }
}

/// What AI 构图 changed, for the line under the viewfinder.
struct FramingChange: Equatable {
    var zoom: Double?
    var levelled: Double?
    var placed: CompositionRecipe?
}

/// Works out, from what is in the frame, the window that makes the best picture of it: the main thing on its
/// composition point (a third, the centre, the horizon line), big enough, whole, and the picture level. Only
/// ever zooms in (up to `maximumZoom`); it cannot see past the edges of the frame.
enum AutoFramer {
    static let maximumZoom = 1.8
    /// Portrait frames: width / height.
    static let aspect = 3.0 / 4.0
    /// How much of the picture's height the default postcard front (风景印, a 186 x 201 window) shows: it crops a 3:4
    /// picture to about 81% of its height. What is being shot must fit in that much, or the card cuts it. The other
    /// fronts are wider still; a camera margin can't cover those for an upright picture, so they are left to the card.
    static let cardShownHeight = (186.0 / 201.0 > aspect) ? aspect / (186.0 / 201.0) : 1.0

    static func framing(for advice: CoachAdvice, reading: SceneReading) -> (Framing, FramingChange) {
        var change = FramingChange()
        let angle = levelAngle(for: reading)
        if angle != 0 { change.levelled = abs(angle) }

        // The largest window that still fills the frame once turned.
        let fitTurn = fitTurn(angle: angle)
        var scale = fitTurn

        // Put the main thing on its point: the window must be small enough for the point to reach its target.
        var key: CGPoint?
        var target: CGPoint?
        if let k = advice.keyPoint, let t = advice.target {
            key = k
            target = t
            for (kv, tv) in [(Double(k.x), Double(t.x)), (Double(k.y), Double(t.y))] where abs(kv - tv) > 0.02 {
                if tv > 0.01 { scale = min(scale, kv / tv) }
                if tv < 0.99 { scale = min(scale, (1 - kv) / (1 - tv)) }
            }
        }

        // The trained view model's window: as close as it chose.
        if advice.recipe == .learned, let window = reading.learned { scale = min(scale, window.scale) }

        // Big enough: a small person or thing gets closer.
        let subject = subjectBox(advice: advice, reading: reading)
        if let box = subject {
            let wanted: Double
            switch advice.intent {
            case .person(.fullBody):
                // Small and whole: three-quarter, head to knees filling about three quarters of the height.
                wanted = Double(box.height) / (reading.mainPerson?.threeQuarter != nil ? 0.75 : 0.62)
            case .person(.halfBody): wanted = Double(box.height) / 0.75
            case .person(.closeUp): wanted = Double(box.height) / 0.8
            case .group: wanted = Double(max(box.width / 0.8, box.height / 0.75))
            default: wanted = (Double(box.width * box.height) / 0.12).squareRoot()
            }
            scale = min(scale, max(wanted, 0))
        }
        scale = min(fitTurn, max(1 / maximumZoom, scale))

        // Whole: never cut what is being shot; give room back until it fits.
        var centre = window(scale: scale, angle: angle, key: key, target: target)
        if let box = subject?.insetBy(dx: -0.02, dy: -0.02) {
            while scale < fitTurn - 0.001,
                  !contains(centre: centre, scale: scale, box: box) || !fitsCard(scale: scale, box: box) {
                scale = min(fitTurn, scale + 0.04)
                centre = window(scale: scale, angle: angle, key: key, target: target)
            }
        }
        if scale < 0.97 { change.zoom = 1 / scale }
        if key != nil, let target, let key, abs(key.x - target.x) > 0.02 || abs(key.y - target.y) > 0.02 { change.placed = advice.recipe }
        return (Framing(centre: centre, scale: scale, angle: angle), change)
    }

    /// How far to turn the picture to level it, in degrees clockwise. The phone's own tilt comes first: it is
    /// measured, and a straight scene held straight reads 0, so levelling can never tilt it. Vision's horizon is
    /// only a fallback without motion data: indoors it finds "horizons" in mantels, shelves and walls, and a
    /// slightly wrong one used to win over the phone and turn a straight room crooked.
    static func levelAngle(for reading: SceneReading) -> Double {
        if let roll = reading.roll { return levelAngle(roll: roll) }
        if let tilt = reading.horizonTilt { return levelAngle(roll: tilt * 180 / .pi) }
        return 0
    }

    /// A tilt worth levelling: under 0.6 degrees is already straight; over 10 is meant.
    static func levelAngle(roll: Double) -> Double {
        abs(roll) < 0.6 || abs(roll) > 10 ? 0 : roll
    }

    /// The largest window that still fills the frame once turned by `angle` degrees.
    static func fitTurn(angle: Double) -> Double {
        let radians = abs(angle) * .pi / 180
        let c = cos(radians), s = sin(radians)
        return min(1 / (c + s / aspect), 1 / (c + s * aspect))
    }

    /// The window's centre that puts `key` on `target`, kept on the frame even once it is turned.
    static func window(scale: Double, angle: Double = 0, key: CGPoint?, target: CGPoint?) -> CGPoint {
        var x = 0.5, y = 0.5
        if let key, let target {
            x = Double(key.x) - scale * Double(target.x) + scale / 2
            y = Double(key.y) - scale * Double(target.y) + scale / 2
        }
        let radians = abs(angle) * .pi / 180
        let c = cos(radians), s = sin(radians)
        let halfX = min(0.5, scale / 2 * (c + s / aspect))
        let halfY = min(0.5, scale / 2 * (c + s * aspect))
        return CGPoint(x: min(max(x, halfX), 1 - halfX), y: min(max(y, halfY), 1 - halfY))
    }

    /// Tall enough room in the window for the subject to stay whole on the default card front.
    static func fitsCard(scale: Double, box: CGRect) -> Bool {
        let clipped = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull else { return true }
        return Double(clipped.height) <= scale * cardShownHeight + 0.001
    }

    static func contains(centre: CGPoint, scale: Double, box: CGRect) -> Bool {
        let half = scale / 2
        let clipped = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull else { return true }
        let slack = 0.001
        return Double(clipped.minX) >= Double(centre.x) - half - slack && Double(clipped.maxX) <= Double(centre.x) + half + slack
            && Double(clipped.minY) >= Double(centre.y) - half - slack && Double(clipped.maxY) <= Double(centre.y) + half + slack
    }

    /// What is being shot, as a box: everyone in a group, the main person, or the main thing.
    static func subjectBox(advice: CoachAdvice, reading: SceneReading) -> CGRect? {
        switch advice.intent {
        case .group:
            return reading.people.map(\.body).reduce(nil) { $0?.union($1) ?? $1 }
        case let .person(framing):
            guard let person = reading.mainPerson else { return nil }
            if framing == .closeUp, let face = person.face {
                return face.insetBy(dx: -face.width * 0.8, dy: -face.height * 0.9)
            }
            if framing == .fullBody, let kept = person.threeQuarter { return kept }
            return person.body
        case let .subject(point):
            return reading.subjects.first { $0.insetBy(dx: -0.03, dy: -0.03).contains(point) }
        case .scenery, .street:
            return nil
        }
    }
}
