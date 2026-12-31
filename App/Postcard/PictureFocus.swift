import CoreGraphics

/// Which point of a picture the fronts keep in the middle of their picture windows, so that nobody's head is cut off.
/// The windows differ in shape and all use the same point: what the tightest one shows, the others show too.
/// Plain functions, so they can be tested without drawing anything.
enum PictureFocus {
    /// The picture windows of the fronts, in points. 留白 shows the least of a picture's height, 风景印 of its width.
    static let windows = [CGSize(width: 186, height: 201), CGSize(width: 300, height: 132), CGSize(width: 304, height: 150),
                          CGSize(width: 158, height: 116), CGSize(width: 220, height: 126), CGSize(width: 332, height: 221)]

    /// `focus`, moved no further than it takes for every front to show the heads of these faces whole. When they are
    /// too far apart for that, the larger ones count. Faces are 0 to 1 across and down the picture.
    static func keeping(_ faces: [CGRect], from focus: CGPoint, image: CGSize) -> CGPoint {
        guard !faces.isEmpty, image.width > 0, image.height > 0 else { return focus }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let heads = faces.sorted { $0.width * $0.height > $1.width * $1.height }
            .map { PostmarkPlacement.head(of: $0).intersection(whole) }.filter { !$0.isNull && !$0.isEmpty }
        let filled = windows.map { FilledImage.filledSize(of: image, in: $0) }
        let across = zip(windows, filled).map { $0.width / $1.width }.min() ?? 1
        let down = zip(windows, filled).map { $0.height / $1.height }.min() ?? 1
        return CGPoint(x: moved(focus.x, shown: across, over: heads.map { ($0.minX, $0.maxX) }),
                       y: moved(focus.y, shown: down, over: heads.map { ($0.minY, $0.maxY) }))
    }

    /// The same along one side, where a window shows the part `shown` of the picture.
    private static func moved(_ focus: CGFloat, shown: CGFloat, over heads: [(low: CGFloat, high: CGFloat)]) -> CGFloat {
        guard let first = heads.first, shown < 1 else { return focus }
        let half = shown / 2
        func inside(_ middle: CGFloat) -> CGFloat { min(1 - half, max(half, middle)) }
        // A face larger than the window: its middle.
        guard first.high - first.low <= shown else { return inside((first.low + first.high) / 2) }
        var low = first.low, high = first.high
        for head in heads.dropFirst() where max(high, head.high) - min(low, head.low) <= shown {
            (low, high) = (min(low, head.low), max(high, head.high))
        }
        // A little air between a head and the window's edge, where there is room for it.
        let air = min(shown * 0.06, (shown - (high - low)) / 2)
        let middle = inside(focus)
        let kept = inside(min(low - air + half, max(high + air - half, middle)))
        return abs(kept - middle) < 0.0001 ? focus : kept
    }
}
