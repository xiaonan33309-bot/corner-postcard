import CoreGraphics

/// Which part of a picture each front shows when the person has not chosen it. The picture fills its window, so a
/// front cuts along one side only, and each window cuts a different amount: 留白 shows a third of a tall photo, 风景印
/// four fifths. Every front therefore finds its own point, and none gives up more of the picture for another's sake.
/// Plain functions, so they can be tested without drawing anything. Everything is 0 to 1 across and down the picture.
enum PictureFocus {
    /// What is known about a picture.
    struct Scene {
        /// The middle of what draws the eye, nil when nothing stands out.
        var subject: CGPoint?
        var faces: [CGRect] = []
        /// AI 构图 framed it: its subject is where it belongs in the whole frame.
        var framed = false
    }

    /// The point of the picture that goes to the middle of a window of this size.
    static func point(for window: CGSize, image: CGSize, scene: Scene) -> CGPoint {
        guard image.width > 0, image.height > 0, window.width > 0, window.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        let filled = FilledImage.filledSize(of: image, in: window)
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let faces = scene.faces.filter { !$0.intersection(whole).isEmpty }.sorted { $0.width * $0.height > $1.width * $1.height }
        let heads = faces.map { PostmarkPlacement.head(of: $0).intersection(whole) }
        let across = window.width / filled.width, down = window.height / filled.height
        var wanted: CGFloat?
        // Someone large enough to be what the picture is about: eyes on the upper third of the window, as in any
        // portrait. Not where the camera has framed them already and the window cuts little of that away.
        if let face = faces.first, heads[0].height > down * 0.2, !scene.framed || down < 0.6 {
            wanted = face.minY + face.height * 0.4 + down / 6
        }
        return CGPoint(x: along(shown: across, subject: scene.subject?.x, wanted: nil, framed: scene.framed,
                                heads: heads.map { ($0.minX, $0.maxX) }),
                       y: along(shown: down, subject: scene.subject?.y, wanted: wanted, framed: scene.framed,
                                heads: heads.map { ($0.minY, $0.maxY) }))
    }

    /// The middle of the part `shown` along one side.
    private static func along(shown: CGFloat, subject: CGFloat?, wanted: CGFloat?, framed: Bool,
                              heads: [(low: CGFloat, high: CGFloat)]) -> CGFloat {
        guard shown < 0.9999 else { return 0.5 }
        let half = shown / 2
        func inside(_ middle: CGFloat) -> CGFloat { min(1 - half, max(half, middle)) }
        // A framed picture stays centred, so its subject stays on its third.
        let start = inside(wanted ?? (framed ? 0.5 : subject ?? 0.5))
        /// Moved no further than it takes to show this stretch, with some air around it where there is room.
        func showing(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let air = min(shown * 0.08, (shown - (high - low)) / 2)
            return inside(min(low - air + half, max(high + air - half, start)))
        }
        guard let first = heads.first else {
            guard framed, let subject else { return start }
            // No front cuts the subject off or leaves it at its very edge.
            return showing(subject - shown * 0.1, subject + shown * 0.1)
        }
        // A head larger than the window: its middle.
        guard first.high - first.low <= shown else { return inside((first.low + first.high) / 2) }
        // Everybody who fits, the larger ones first.
        var low = first.low, high = first.high
        for head in heads.dropFirst() where max(high, head.high) - min(low, head.low) <= shown {
            (low, high) = (min(low, head.low), max(high, head.high))
        }
        return showing(low, high)
    }
}
