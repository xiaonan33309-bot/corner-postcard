import Foundation

// What AI 构图 reads from one viewfinder frame, in plain values so the coaching rules run the same in tests.
//
// Coordinates are the upright viewfinder, normalised to 0...1 with the origin at the top left and y down.

/// Body joints the coach looks at.
enum BodyJoint: String, CaseIterable, Hashable {
    case nose, leftEye, rightEye, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
}

/// How much of a person the frame shows.
enum PersonFraming: Equatable {
    /// Head and shoulders.
    case closeUp
    /// Down to the waist or thighs.
    case halfBody
    /// Head to feet.
    case fullBody
}

struct PersonReading: Equatable {
    /// The visible body.
    var body: CGRect
    var face: CGRect?
    var joints: [BodyJoint: CGPoint] = [:]
    /// Which way the face looks: -1 toward the left edge, +1 toward the right, nil when unknown.
    var gaze: Double?

    /// Where the eyes are: from the eye joints, else from the face box.
    var eyes: CGPoint? {
        if let left = joints[.leftEye], let right = joints[.rightEye] {
            return CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        }
        if let face { return CGPoint(x: face.midX, y: face.minY + face.height * 0.4) }
        return joints[.nose]
    }

    /// The head as a box, for checking what stands behind it.
    var head: CGRect {
        if let face { return face.insetBy(dx: -face.width * 0.1, dy: -face.height * 0.2) }
        let width = body.width * 0.45
        return CGRect(x: body.midX - width / 2, y: body.minY, width: width, height: width * 1.2)
    }

    /// The lowest point of the feet, when both ankles or one is seen.
    var feet: Double? {
        let ankles = [joints[.leftAnkle], joints[.rightAnkle]].compactMap { $0 }
        guard !ankles.isEmpty else { return nil }
        // The sole is a little below the ankle joint.
        return ankles.map { Double($0.y) }.max()! + Double(body.height) * 0.03
    }

    var hips: Double? { Self.mean([joints[.leftHip], joints[.rightHip]]) }

    var knees: Double? { Self.mean([joints[.leftKnee], joints[.rightKnee]]) }

    /// A whole figure that is small in the frame (under 60% of its height, seated at a table or standing far off)
    /// is better shot from the head to just below the knees, the classic three-quarter shot, than whole and tiny:
    /// the box to keep, or nil when the person is big enough or the knees are not seen.
    var threeQuarter: CGRect? {
        guard framing == .fullBody, Double(body.height) < 0.6, let knees, knees > Double(body.minY) + Double(body.height) * 0.4
        else { return nil }
        let bottom = min(Double(body.maxY), knees + Double(body.height) * 0.06)
        return CGRect(x: body.minX, y: body.minY, width: body.width, height: CGFloat(bottom) - body.minY)
    }

    var framing: PersonFraming {
        if let feet, feet <= 1.0 { return .fullBody }
        if hips != nil || Double(body.height) > 0.45 { return .halfBody }
        return .closeUp
    }

    static func mean(_ points: [CGPoint?]) -> Double? {
        let found = points.compactMap { $0 }
        guard !found.isEmpty else { return nil }
        return found.reduce(0) { $0 + Double($1.y) } / Double(found.count)
    }
}

/// A straight edge in the picture, such as a kerb, a roofline or a pole.
struct LineSegment: Equatable {
    var a: CGPoint
    var b: CGPoint

    var length: Double { hypot(Double(b.x - a.x), Double(b.y - a.y)) }
    var top: CGPoint { a.y <= b.y ? a : b }
    var bottom: CGPoint { a.y <= b.y ? b : a }

    /// Degrees away from vertical, 0 for a plumb line, up to 90 for a level one.
    var offVertical: Double {
        let dx = abs(Double(b.x - a.x)), dy = abs(Double(b.y - a.y))
        return atan2(dx, dy) * 180 / .pi
    }

    /// Distance from a point to the infinite line through the segment.
    func distance(to point: CGPoint) -> Double {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let length = hypot(dx, dy)
        guard length > 1e-9 else { return hypot(Double(point.x - a.x), Double(point.y - a.y)) }
        return abs(dy * Double(point.x - a.x) - dx * Double(point.y - a.y)) / length
    }
}

/// What the trained view model (ViewAdjustNet) says about the frame: the window of it that makes the best
/// picture, one of the candidates it was trained on (`candidates`).
struct LearnedWindow: Equatable {
    /// The window's centre, as shares of the frame (y down), and its size as a share of the frame's width and height.
    var centre = CGPoint(x: 0.5, y: 0.5)
    var scale = 1.0
    /// How sure the model is of this window, 0...1, and how good it thinks the whole frame already is.
    var confidence = 0.0
    var whole = 0.0

    var isWholeFrame: Bool { scale > 0.99 }

    /// The windows ViewAdjustNet scores, in the order of its `windows` output: the whole frame, then a 4 x 4 grid of
    /// windows 0.8 of the frame and a 4 x 4 grid at 0.64 (1.56x zoom), row by row from the top left. Keep in step
    /// with candidate_windows() in Training (tools: viewadjust*_kaggle.py); the model's metadata lists them too.
    static let candidates: [(x: Double, y: Double, scale: Double)] = {
        var out: [(x: Double, y: Double, scale: Double)] = [(0.5, 0.5, 1)]
        for s in [0.8, 0.64] {
            let first = s / 2, step = (1 - s) / 3
            for row in 0 ..< 4 {
                for column in 0 ..< 4 { out.append((first + Double(column) * step, first + Double(row) * step, s)) }
            }
        }
        return out
    }()

    /// The best window from the model's scores, one for each candidate. Nil when the scores do not fit.
    init?(scores: [Double]) {
        guard scores.count == Self.candidates.count, let best = scores.indices.max(by: { scores[$0] < scores[$1] }),
              scores.allSatisfy({ $0.isFinite }) else { return nil }
        let window = Self.candidates[best]
        centre = CGPoint(x: window.x, y: window.y)
        scale = window.scale
        confidence = scores[best]
        whole = scores[0]
    }

    init(centre: CGPoint, scale: Double, confidence: Double = 0.5, whole: Double = 0.1) {
        self.centre = centre
        self.scale = scale
        self.confidence = confidence
        self.whole = whole
    }
}

/// Everything AI 构图 knows about the frame in front of the camera.
struct SceneReading: Equatable {
    var people: [PersonReading] = []
    /// Salient things that are not people, the most important first.
    var subjects: [CGRect] = []
    /// How far the horizon leans, in radians, counterclockwise as seen on screen. Nil when there is none.
    var horizonTilt: Double?
    /// Where the horizon crosses the middle of the frame, 0 at the top.
    var horizonY: Double?
    var lines: [LineSegment] = []
    /// Where the receding lines meet, when they do.
    var vanishingPoint: CGPoint?
    var tags: Set<SceneTag> = []
    var luminance = LuminanceStats()
    /// How far the phone is turned clockwise from upright, in degrees. Nil without motion data.
    var roll: Double?
    /// The trained view model's advice, when the app ships one.
    var learned: LearnedWindow?

    /// The people, largest first.
    var mainPerson: PersonReading? { people.first }

    /// Lines that run into the vanishing point.
    var leadingLines: [LineSegment] {
        guard let point = vanishingPoint else { return [] }
        return lines.filter { $0.offVertical > 12 && $0.offVertical < 80 && $0.distance(to: point) < 0.035 }
    }
}

enum SceneTag: String, CaseIterable, Hashable {
    case sky, sunset, night, portrait, landscape, architecture, food
}

/// Brightness of the frame in display (gamma) units, 0 black to 1 white.
struct LuminanceStats: Equatable {
    static let bins = 32
    static let columns = 9, rows = 12

    /// Share of pixels in each of `bins` equal brightness bins; sums to 1.
    var histogram: [Double] = Array(repeating: 1 / Double(LuminanceStats.bins), count: LuminanceStats.bins)
    /// Mean brightness of each cell of a `columns` x `rows` grid, row by row from the top.
    var grid: [Double] = Array(repeating: 0.5, count: LuminanceStats.columns * LuminanceStats.rows)

    /// How far apart the darkest and brightest few per cent are: low for a flat, grey scene.
    var spread: Double {
        var total = 0.0, low = 0.0, high = 1.0
        var foundLow = false
        for (index, share) in histogram.enumerated() {
            total += share
            if !foundLow && total >= 0.03 { low = Double(index) / Double(Self.bins); foundLow = true }
            if total >= 0.97 { high = Double(index + 1) / Double(Self.bins); break }
        }
        return high - low
    }

    var mean: Double {
        histogram.enumerated().reduce(0) { $0 + $1.element * (Double($1.offset) + 0.5) / Double(Self.bins) }
    }

    /// Share of pixels that would be blown out (top bin) after shifting exposure by `ev` stops.
    func clippedHighlights(afterEV ev: Double = 0) -> Double {
        let gain = pow(2, ev / 2.2)
        var clipped = 0.0
        for (index, share) in histogram.enumerated() {
            let low = Double(index) / Double(Self.bins), high = Double(index + 1) / Double(Self.bins)
            // The part of this bin that lands at or above 31/32 once brightened.
            let limit = (Double(Self.bins - 1) / Double(Self.bins)) / gain
            if low >= limit { clipped += share } else if high > limit { clipped += share * (high - limit) / (high - low) }
        }
        return clipped
    }

    /// Where a bright sky meets darker ground: the row boundary with the sharpest drop in brightness,
    /// 0 at the top. Nil when no boundary stands out.
    func skyLine() -> Double? {
        let rowMeans = (0 ..< Self.rows).map { row in
            grid[(row * Self.columns) ..< ((row + 1) * Self.columns)].reduce(0, +) / Double(Self.columns)
        }
        var best: (drop: Double, row: Int)?
        for row in 1 ..< Self.rows - 1 {
            let above = rowMeans[max(0, row - 2) ..< row].reduce(0, +) / Double(row - max(0, row - 2))
            let below = rowMeans[row ..< min(Self.rows, row + 2)].reduce(0, +) / Double(min(Self.rows, row + 2) - row)
            let drop = above - below
            if drop > (best?.drop ?? 0.12) { best = (drop, row) }
        }
        guard let best else { return nil }
        return Double(best.row) / Double(Self.rows)
    }

    /// Mean brightness over a region, from the grid.
    func mean(in rect: CGRect) -> Double {
        var sum = 0.0, count = 0.0
        for row in 0 ..< Self.rows {
            for column in 0 ..< Self.columns {
                let cell = CGRect(x: Double(column) / Double(Self.columns), y: Double(row) / Double(Self.rows),
                                  width: 1 / Double(Self.columns), height: 1 / Double(Self.rows))
                let overlap = cell.intersection(rect)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
                let weight = Double(overlap.width * overlap.height)
                sum += grid[row * Self.columns + column] * weight
                count += weight
            }
        }
        return count > 0 ? sum / count : mean
    }
}
