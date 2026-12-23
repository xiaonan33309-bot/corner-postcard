import Foundation

/// Finds the straight lines of a small grey picture (kerbs, rooflines, rails, poles) and the point where the
/// receding ones meet. Plain arithmetic, a few milliseconds on a 120 x 160 picture.
enum LineFinder {
    /// `pixels` is `width` x `height` grey values, row by row from the top of the upright picture.
    static func lines(in pixels: [UInt8], width: Int, height: Int, maxLines: Int = 14) -> [LineSegment] {
        guard width > 8, height > 8, pixels.count >= width * height else { return [] }
        // 1. Edges: Sobel gradient, keeping the strongest few per cent.
        var magnitude = [Float](repeating: 0, count: width * height)
        var direction = [Float](repeating: 0, count: width * height)
        for y in 1 ..< height - 1 {
            for x in 1 ..< width - 1 {
                func p(_ dx: Int, _ dy: Int) -> Float { Float(pixels[(y + dy) * width + x + dx]) }
                let gx = (p(1, -1) + 2 * p(1, 0) + p(1, 1)) - (p(-1, -1) + 2 * p(-1, 0) + p(-1, 1))
                let gy = (p(-1, 1) + 2 * p(0, 1) + p(1, 1)) - (p(-1, -1) + 2 * p(0, -1) + p(1, -1))
                magnitude[y * width + x] = (gx * gx + gy * gy).squareRoot()
                direction[y * width + x] = atan2(gy, gx)
            }
        }
        let sorted = magnitude.sorted(by: >)
        let threshold = max(60, sorted[min(sorted.count - 1, width * height / 11)])
        var edges: [Int] = []
        for index in 0 ..< magnitude.count where magnitude[index] >= threshold { edges.append(index) }
        guard edges.count > 20 else { return [] }

        // 2. Hough transform: each edge votes for the lines through it that run along the edge.
        let thetas = 90
        let diagonal = Int((Double(width * width + height * height)).squareRoot().rounded(.up))
        let rhos = diagonal * 2 + 1
        var accumulator = [Int32](repeating: 0, count: thetas * rhos)
        var cosines = [Double](), sines = [Double]()
        for t in 0 ..< thetas {
            let angle = Double(t) * .pi / Double(thetas)
            cosines.append(cos(angle)); sines.append(sin(angle))
        }
        for index in edges {
            let x = Double(index % width), y = Double(index / width)
            // The line runs across the gradient, so its normal is the gradient direction (± a little).
            var normal = Double(direction[index])
            if normal < 0 { normal += .pi }
            let centre = Int((normal / .pi * Double(thetas)).rounded()) % thetas
            for offset in -3 ... 3 {
                let t = (centre + offset + thetas) % thetas
                let rho = Int((x * cosines[t] + y * sines[t]).rounded()) + diagonal
                accumulator[t * rhos + rho] += 1
            }
        }

        // 3. Peaks, strongest first, each one cleared around before the next.
        let minimumVotes = Int32(max(12, min(width, height) / 5))
        let minimumLength = Double(min(width, height)) * 0.2
        var found: [LineSegment] = []
        var isEdge = [Bool](repeating: false, count: width * height)
        for index in edges { isEdge[index] = true }
        for _ in 0 ..< maxLines * 3 {
            guard let best = accumulator.indices.max(by: { accumulator[$0] < accumulator[$1] }),
                  accumulator[best] >= minimumVotes else { break }
            let t = best / rhos, rho = Double(best % rhos - diagonal)
            for dt in -4 ... 4 {
                let tt = (t + dt + thetas) % thetas
                // Wrapping past 180 degrees flips the sign of rho.
                let flip = (t + dt < 0 || t + dt >= thetas)
                let base = Int(flip ? -rho : rho) + diagonal
                for dr in -4 ... 4 where base + dr >= 0 && base + dr < rhos {
                    accumulator[tt * rhos + base + dr] = 0
                }
            }
            if let segment = segment(theta: Double(t) * .pi / Double(thetas), rho: rho, edges: isEdge,
                                     width: width, height: height, minimumLength: minimumLength) {
                found.append(segment)
                if found.count >= maxLines { break }
            }
        }
        return found
    }

    /// The longest run of edge pixels along a Hough line, allowing short gaps, as a normalised segment.
    private static func segment(theta: Double, rho: Double, edges: [Bool], width: Int, height: Int,
                                minimumLength: Double) -> LineSegment? {
        let c = cos(theta), s = sin(theta)
        // A point on the line and the direction along it.
        let x0 = rho * c, y0 = rho * s
        let dx = -s, dy = c
        let reach = Double(width + height)
        var runStart: (Double, Double)?
        var lastHit: (Double, Double)?
        var gap = 0
        var best: ((Double, Double), (Double, Double))?
        var bestLength = 0.0
        var step = -reach
        while step <= reach {
            let x = x0 + dx * step, y = y0 + dy * step
            let xi = Int(x.rounded()), yi = Int(y.rounded())
            var hit = false
            if xi >= 0, yi >= 0, xi < width, yi < height {
                // Accept an edge right on the line or one pixel to either side.
                for (ox, oy) in [(0, 0), (Int(c.rounded()), Int(s.rounded())), (-Int(c.rounded()), -Int(s.rounded()))] {
                    let px = xi + ox, py = yi + oy
                    if px >= 0, py >= 0, px < width, py < height, edges[py * width + px] { hit = true; break }
                }
            }
            if hit {
                if runStart == nil { runStart = (x, y) }
                lastHit = (x, y)
                gap = 0
            } else if runStart != nil {
                gap += 1
                if gap > 4 {
                    if let start = runStart, let end = lastHit {
                        let length = hypot(end.0 - start.0, end.1 - start.1)
                        if length > bestLength { bestLength = length; best = (start, end) }
                    }
                    runStart = nil; lastHit = nil; gap = 0
                }
            }
            step += 1
        }
        if let start = runStart, let end = lastHit {
            let length = hypot(end.0 - start.0, end.1 - start.1)
            if length > bestLength { bestLength = length; best = (start, end) }
        }
        guard let best, bestLength >= minimumLength else { return nil }
        return LineSegment(a: CGPoint(x: best.0.0 / Double(width - 1), y: best.0.1 / Double(height - 1)),
                           b: CGPoint(x: best.1.0 / Double(width - 1), y: best.1.1 / Double(height - 1)))
    }

    /// Where three or more slanted lines meet, as in a street or corridor seen end on. Nil when they do not.
    static func vanishingPoint(of lines: [LineSegment]) -> CGPoint? {
        // Lines into the distance slant; plumb and level lines say nothing about where they go.
        let slanted = lines.filter { $0.offVertical > 12 && $0.offVertical < 80 && $0.length > 0.12 }
        guard slanted.count >= 3 else { return nil }
        var candidates: [CGPoint] = []
        for i in 0 ..< slanted.count {
            for j in i + 1 ..< slanted.count {
                if let point = intersection(slanted[i], slanted[j]),
                   point.x > -0.2, point.x < 1.2, point.y > -0.2, point.y < 1.2 {
                    candidates.append(point)
                }
            }
        }
        var best: (point: CGPoint, support: Double, count: Int)?
        for candidate in candidates {
            let near = slanted.filter { $0.distance(to: candidate) < 0.03 }
            // Lines must come in from both sides, or it is one bundle of parallel edges.
            let left = near.contains { Double($0.top.x + $0.bottom.x) / 2 < Double(candidate.x) }
            let right = near.contains { Double($0.top.x + $0.bottom.x) / 2 > Double(candidate.x) }
            guard near.count >= 3, left, right else { continue }
            let support = near.reduce(0) { $0 + $1.length }
            if support > (best?.support ?? 0) { best = (candidate, support, near.count) }
        }
        guard let best else { return nil }
        // Refine: the mean of the intersections close to the winner.
        let close = candidates.filter { hypot(Double($0.x - best.point.x), Double($0.y - best.point.y)) < 0.04 }
        let x = close.reduce(0) { $0 + Double($1.x) } / Double(close.count)
        let y = close.reduce(0) { $0 + Double($1.y) } / Double(close.count)
        return CGPoint(x: x, y: y)
    }

    static func intersection(_ p: LineSegment, _ q: LineSegment) -> CGPoint? {
        let x1 = Double(p.a.x), y1 = Double(p.a.y), x2 = Double(p.b.x), y2 = Double(p.b.y)
        let x3 = Double(q.a.x), y3 = Double(q.a.y), x4 = Double(q.b.x), y4 = Double(q.b.y)
        let d = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
        guard abs(d) > 1e-9 else { return nil }
        let t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / d
        return CGPoint(x: x1 + t * (x2 - x1), y: y1 + t * (y2 - y1))
    }
}
