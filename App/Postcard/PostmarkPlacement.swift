import CoreGraphics
import Foundation

/// Where the postmark goes on a front whose postmark lies on the picture: its usual place, unless a face is there.
/// Plain functions, so they can be tested without drawing anything. Every rectangle is in the front's 332 x 221
/// points, faces are 0 to 1 across and down the picture.
enum PostmarkPlacement {
    /// The first spot that keeps clear of every face; when none does, the one that covers least of them.
    static func choose(_ spots: [CGRect], window: CGRect, image: CGSize, focus: CGPoint, faces: [CGRect]) -> CGRect {
        guard let usual = spots.first else { return .zero }
        let heads = faces.map { shown(head(of: $0), window: window, image: image, focus: focus).intersection(window) }
            .filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard !heads.isEmpty else { return usual }
        var best = usual, least = CGFloat.infinity
        for spot in spots {
            let covered = heads.reduce(CGFloat(0)) { $0 + cover(of: $1, by: spot) }
            if covered == 0 { return spot }
            if covered < least { (best, least) = (spot, covered) }
        }
        return best
    }

    /// A found face runs from the brows to the chin; the head has hair and ears around it.
    static func head(of face: CGRect) -> CGRect {
        CGRect(x: face.minX - face.width * 0.2, y: face.minY - face.height * 0.4,
               width: face.width * 1.4, height: face.height * 1.5)
    }

    /// Where the heads of upper bodies without a found face are. Vision's boxes, which count y from the bottom.
    static func heads(of bodies: [CGRect], without faces: [CGRect]) -> [CGRect] {
        bodies.filter { body in !faces.contains { body.contains(CGPoint(x: $0.midX, y: $0.midY)) } }
            .map { CGRect(x: $0.midX - $0.width * 0.25, y: $0.maxY - $0.height * 0.4,
                          width: $0.width * 0.5, height: $0.height * 0.35) }
    }

    /// A part of the picture as it lies on the front, where the picture fills `window` around `focus`.
    static func shown(_ part: CGRect, window: CGRect, image: CGSize, focus: CGPoint) -> CGRect {
        let filled = FilledImage.filledSize(of: image, in: window.size)
        let x = window.minX + FilledImage.edge(focus.x, shown: filled.width, box: window.width)
        let y = window.minY + FilledImage.edge(focus.y, shown: filled.height, box: window.height)
        return CGRect(x: x + part.minX * filled.width, y: y + part.minY * filled.height,
                      width: part.width * filled.width, height: part.height * filled.height)
    }

    /// The part of the picture (0 to 1) that lies under a rectangle of the front.
    static func part(under spot: CGRect, window: CGRect, image: CGSize, focus: CGPoint) -> CGRect {
        let whole = shown(CGRect(x: 0, y: 0, width: 1, height: 1), window: window, image: image, focus: focus)
        let area = spot.intersection(window)
        guard !area.isNull, whole.width > 0, whole.height > 0 else { return .null }
        return CGRect(x: (area.minX - whole.minX) / whole.width, y: (area.minY - whole.minY) / whole.height,
                      width: area.width / whole.width, height: area.height / whole.height)
    }

    /// How much of a head the round postmark covers, 0 to 1.
    private static func cover(of head: CGRect, by spot: CGRect) -> CGFloat {
        let steps = 12
        var inside = 0
        for row in 0 ..< steps {
            for column in 0 ..< steps {
                let x = head.minX + (CGFloat(column) + 0.5) / CGFloat(steps) * head.width
                let y = head.minY + (CGFloat(row) + 0.5) / CGFloat(steps) * head.height
                if hypot(x - spot.midX, y - spot.midY) < spot.width / 2 { inside += 1 }
            }
        }
        return CGFloat(inside) / CGFloat(steps * steps)
    }
}

/// How bright a picture is, part by part: a small grid of its light (0 black, 1 white), rows from the top.
struct PictureTone {
    static let side = 48
    let light: [Float]

    init(light: [Float]) { self.light = light }

    /// The mean light of a part of the picture (0 to 1), nil when the part lies outside it.
    func mean(in part: CGRect) -> Float? {
        guard !part.isNull, light.count == Self.side * Self.side else { return nil }
        func cells(_ low: CGFloat, _ high: CGFloat) -> Range<Int> {
            let side = CGFloat(Self.side)
            let from = Int(max(0, min(side, low * side))), to = Int(max(0, min(side, (high * side).rounded(.up))))
            return from ..< max(from, to)
        }
        let rows = cells(part.minY, part.maxY), columns = cells(part.minX, part.maxX)
        guard !rows.isEmpty, !columns.isEmpty else { return nil }
        var sum: Float = 0
        for row in rows { for column in columns { sum += light[row * Self.side + column] } }
        return sum / Float(rows.count * columns.count)
    }
}
