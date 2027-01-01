import Foundation

/// A point on the earth, in degrees.
struct MapPoint: Codable, Hashable {
    var latitude: Double
    var longitude: Double

    /// Great-circle distance in metres.
    func distance(to other: MapPoint) -> Double {
        let radius = 6_371_000.0
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * atan2(sqrt(a), sqrt(max(0, 1 - a)))
    }
}

/// A postcard someone put on the 街角地图. Only the finished postcard image travels, never the photo; the place is
/// already coarse when it is uploaded.
struct SharedPostcard: Codable, Identifiable, Hashable {
    var id: String
    var nickname: String
    /// Traveller number, eight characters.
    var code: String
    var place: String
    var point: MapPoint
    var taken: Date
    /// The front the uploader chose (PostcardLayout raw value).
    var layout: String
    /// Width over height of the finished postcard image.
    var aspect: Double
    /// Where the image is: a downloaded file, or a bundled sample's name.
    var imageURL: URL?
    var sampleName: String?
    /// Taken down by the developer after reports. Only ever true for the person's own postcards; nobody else gets them.
    var removed: Bool?

    var number: String { TravellerNumber.formatted(code) }
}

/// How exactly a postcard's place is shown on the shared map.
enum SharePrecision: String, Codable, CaseIterable {
    /// The street block: snapped to a 300 m grid, then moved a little at random inside it.
    case block
    /// Only the city: snapped to a grid about 20 km across.
    case city
}

enum Coarsening {
    static let blockMetres = 300.0
    static let cityMetres = 20_000.0

    /// The point that is uploaded instead of the real one. `jitter` is two numbers from 0 to 1.
    static func coarse(_ point: MapPoint, precision: SharePrecision, jitter: (Double, Double)) -> MapPoint {
        let size = precision == .block ? blockMetres : cityMetres
        let latStep = size / 111_320.0
        let cellLat = (point.latitude / latStep).rounded(.down) * latStep
        // Measured at the cell's middle, so every point of a cell gets the same column width.
        let lonStep = size / (111_320.0 * max(0.05, cos((cellLat + latStep / 2) * .pi / 180)))
        let cellLon = (point.longitude / lonStep).rounded(.down) * lonStep
        // Inside the cell, but kept off its very edge so neighbouring cells never touch.
        let lat = cellLat + latStep * (0.15 + 0.7 * jitter.0)
        let lon = cellLon + lonStep * (0.15 + 0.7 * jitter.1)
        return MapPoint(latitude: min(89.9, max(-89.9, lat)), longitude: lon)
    }

    static func coarse(_ point: MapPoint, precision: SharePrecision) -> MapPoint {
        coarse(point, precision: precision, jitter: (Double.random(in: 0 ... 1), Double.random(in: 0 ... 1)))
    }
}

/// How far the world map reaches around the person: as close as it can while still showing enough postcards.
enum AutoRange {
    /// Radii tried in order, in metres. The last two are a country and the whole world.
    static let steps: [Double] = [500, 1_000, 2_000, 5_000, 20_000, 50_000, 200_000, 1_000_000, 20_000_000]
    static let enough = 8

    /// The first radius around `center` holding at least `enough` postcards (or all of them, while the map holds
    /// fewer), or the whole world.
    static func radius(around center: MapPoint, postcards: [MapPoint]) -> Double {
        let distances = postcards.map { center.distance(to: $0) }
        let needed = min(enough, distances.count)
        guard needed > 0 else { return steps[steps.count - 1] }
        for step in steps where distances.filter({ $0 <= step }).count >= needed {
            return step
        }
        return steps[steps.count - 1]
    }

    /// The widest circle asked for around the person before looking at the whole world.
    static var country: Double { steps[steps.count - 2] }
    static var world: Double { steps[steps.count - 1] }

    /// Nobody has put a postcard up within reach: the closest one there is, to look at that corner instead.
    static func nearest(to point: MapPoint, in postcards: [MapPoint]) -> MapPoint? {
        postcards.min { point.distance(to: $0) < point.distance(to: $1) }
    }

    enum Label: Equatable {
        case metres(Int)
        case kilometres(Int)
        case country
        case world
    }

    static func label(for radius: Double) -> Label {
        switch radius {
        case ..<1_000: return .metres(Int(radius))
        case ..<1_000_000: return .kilometres(Int((radius / 1_000).rounded()))
        case ..<20_000_000: return .country
        default: return .world
        }
    }

    /// Without location: the place with the most postcards, as the middle of the map.
    static func busiest(_ postcards: [MapPoint], cellMetres: Double = 20_000) -> MapPoint? {
        guard !postcards.isEmpty else { return nil }
        let step = cellMetres / 111_320.0
        var cells: [String: [MapPoint]] = [:]
        for point in postcards {
            let key = "\(Int((point.latitude / step).rounded(.down))):\(Int((point.longitude / step).rounded(.down)))"
            cells[key, default: []].append(point)
        }
        guard let best = cells.values.max(by: { $0.count < $1.count }) else { return nil }
        let lat = best.map(\.latitude).reduce(0, +) / Double(best.count)
        let lon = best.map(\.longitude).reduce(0, +) / Double(best.count)
        return MapPoint(latitude: lat, longitude: lon)
    }
}

/// The 街角地图 leans over and shows the buildings in 3D once it is as close as a few streets, and lies flat from
/// further away. There is no button for it: zooming does it.
enum StreetView3D {
    static let pitch = 50.0
    /// Camera distances in metres. Apart, so the map does not go back and forth at the edge between them.
    static let enter = 6_000.0, leave = 8_000.0

    static func isOn(distance: Double, before: Bool) -> Bool { distance < (before ? leave : enter) }
}

/// What a camera looks at. Leaning over, the map reports a region that reaches to the horizon; pins, 附近 and
/// loading go by the part around the middle instead, as large as it would be with the map lying flat.
struct GroundView {
    /// Metres of ground from the top of the screen to the bottom, for each metre of camera distance.
    var scale = 0.54
    /// Screen width over height.
    var aspect = 0.46
    private static let metresPerDegree = 111_320.0

    private static func narrowing(_ latitude: Double) -> Double { max(0.05, cos(latitude * .pi / 180)) }

    /// Learns both from what the map shows while it lies flat with north up, close enough for the earth to be level.
    mutating func learn(distance: Double, latitude: Double, latitudeSpan: Double, longitudeSpan: Double) {
        guard distance > 0, latitudeSpan > 0, latitudeSpan < 5 else { return }
        let aspect = longitudeSpan * Self.narrowing(latitude) / latitudeSpan
        let scale = latitudeSpan * Self.metresPerDegree / distance
        guard (0.2 ... 3).contains(aspect), (0.2 ... 1.5).contains(scale) else { return }
        self.aspect = aspect
        self.scale = scale
    }

    func spans(distance: Double, latitude: Double) -> (latitude: Double, longitude: Double) {
        let height = distance * scale / Self.metresPerDegree
        return (height, height * aspect / Self.narrowing(latitude))
    }

    /// Where a point is on the screen of a map turned by `heading`, said as if north were up: further north is
    /// further up the screen.
    static func turned(_ point: MapPoint, around center: MapPoint, heading: Double) -> MapPoint {
        guard abs(heading.remainder(dividingBy: 360)) > 0.5 else { return point }
        let angle = heading * .pi / 180, narrowing = Self.narrowing(center.latitude)
        let east = (point.longitude - center.longitude).remainder(dividingBy: 360) * narrowing
        let north = point.latitude - center.latitude
        return MapPoint(latitude: center.latitude + east * sin(angle) + north * cos(angle),
                        longitude: center.longitude + (east * cos(angle) - north * sin(angle)) / narrowing)
    }

    /// How far away the camera has to be to get both spans on screen.
    func distance(latitudeSpan: Double, longitudeSpan: Double, latitude: Double) -> Double {
        max(latitudeSpan, longitudeSpan * Self.narrowing(latitude) / aspect) * Self.metresPerDegree / scale
    }
}

/// The way to someone's corner.
enum RouteRules {
    enum Mode { case walk, drive }

    /// What to ask for, in order: on foot when it is close, by car when it is not or when there is no footpath.
    static func modes(distance: Double) -> [Mode] { distance <= 3_000 ? [.walk, .drive] : [.drive] }

    /// "12 min", "1 h 5 min"; never less than a minute.
    static func time(_ seconds: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let minutes = max(1, (seconds / 60).rounded())
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }

    /// The part of the map that shows the whole way between the bars at the top and the card at the bottom, which
    /// together cover about half the screen. `aspect` is the screen's width over its height.
    static func frame(south: Double, north: Double, west: Double, east: Double, aspect: Double) -> (center: MapPoint, latitudeSpan: Double, longitudeSpan: Double) {
        let middle = (south + north) / 2, narrowing = max(0.05, cos(middle * .pi / 180))
        let wide = max((east - west) * 1.4, 0.002)
        let tall = min(max((north - south) * 1.3 / 0.5, wide * narrowing / aspect), 150)
        // The free part of the screen lies above its middle.
        return (MapPoint(latitude: max(-85, middle - tall * 0.09), longitude: (west + east) / 2), tall, min(wide, 340))
    }
}

/// The part of the map 我拍的 opens on.
enum OwnRange {
    /// The most degrees of longitude the points may lie apart. Zoomed all the way out, an iPhone held upright shows
    /// 75 to 90 of the earth's 360 degrees; the rest is room for the pins at the edges.
    static let widest = 65.0

    /// Room for every point, never closer than a few streets. The earth is round: Tokyo and Honolulu are framed
    /// across the Pacific, not around Africa. Points too far apart for one screen: the part with the most of them,
    /// and of two such parts the one with the newest (the last in `points`).
    /// `aspect` is the screen's width over its height.
    static func frame(_ points: [MapPoint], aspect: Double = 0.46) -> (center: MapPoint, latitudeSpan: Double, longitudeSpan: Double)? {
        var best: (shown: [Int], west: Double, width: Double)?
        for start in points {
            // How far east of this point each of them lies.
            let east = points.map { point -> Double in
                let degrees = (point.longitude - start.longitude).truncatingRemainder(dividingBy: 360)
                return degrees < 0 ? degrees + 360 : degrees
            }
            let shown = points.indices.filter { east[$0] <= widest }
            let width = shown.map { east[$0] }.max() ?? 0
            if let best, (best.shown.count, best.shown.last ?? 0, -best.width) >= (shown.count, shown.last ?? 0, -width) { continue }
            best = (shown, start.longitude, width)
        }
        guard let best else { return nil }
        let latitudes = best.shown.map { points[$0].latitude }
        guard let south = latitudes.min(), let north = latitudes.max() else { return nil }
        let middle = (south + north) / 2, wide = max(best.width * 1.4, 0.02)
        let tall = min(max((north - south) * 1.9, wide * max(0.05, cos(middle * .pi / 180)) / aspect), 150)
        // The bar at the bottom and the places above it cover more than what lies over the top of the map.
        return (MapPoint(latitude: max(-85, middle - tall * 0.05), longitude: (best.west + best.width / 2).remainder(dividingBy: 360)),
                tall, wide)
    }
}

/// The places the person has been to, each with its cards: the way to those that are off the screen.
enum OwnAreas {
    /// About a city with what is around it.
    static let reach = 50_000.0

    /// The points of one area together, as places in `points`, which are oldest first. The area of the newest comes
    /// first, and so does the newest in each.
    static func groups(_ points: [MapPoint]) -> [[Int]] {
        var groups: [[Int]] = []
        for index in points.indices.reversed() {
            if let group = groups.firstIndex(where: { points[$0[0]].distance(to: points[index]) <= reach }) {
                groups[group].append(index)
            } else {
                groups.append([index])
            }
        }
        return groups
    }

    /// Only the city of a place name as PlaceFinder writes it: "上海市" from "上海市 徐汇区 武康路", "Paris" from
    /// "Rue de Rivoli, Paris".
    static func city(in place: String) -> String {
        if let comma = place.range(of: ", ", options: .backwards) { return String(place[comma.upperBound...]) }
        func isAsian(_ text: Substring) -> Bool {
            text.range(of: "[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}]", options: .regularExpression) != nil
        }
        let words = place.split(separator: " ")
        guard let first = words.first, words.contains(where: isAsian) else { return place }
        // A foreign city can stay in Latin letters, in more than one word.
        return isAsian(first) ? String(first) : words.prefix { !isAsian($0) }.joined(separator: " ")
    }

    /// What to call an area: the city most of its cards are in.
    static func name(of cities: [String]) -> String? {
        let named = cities.filter { !$0.isEmpty }
        let counts = Dictionary(named.map { ($0, 1) }, uniquingKeysWith: +)
        // The first of the most common ones, so the name does not change between two that are even.
        return named.first { counts[$0] == counts.values.max() }
    }
}

/// The dotted footsteps in 3D: a line drawn on the map makes MapKit flatten the ground again, so there they are
/// single dots.
enum Footsteps {
    static let maxDots = 80

    /// The way from point to point as lines for the flat map, each leg the short way around the earth. MapKit draws a
    /// line over the 180th meridian the long way, so there the line ends at one edge and goes on at the other.
    static func lines(along points: [MapPoint]) -> [[MapPoint]] {
        guard let first = points.first else { return [] }
        var lines: [[MapPoint]] = []
        var line = [first]
        for (from, to) in zip(points, points.dropFirst()) {
            let dLon = (to.longitude - from.longitude).remainder(dividingBy: 360)
            let edge = dLon > 0 ? 180.0 : -180.0
            if abs(from.longitude + dLon) > 180 {
                let latitude = from.latitude + (to.latitude - from.latitude) * (edge - from.longitude) / dLon
                line.append(MapPoint(latitude: latitude, longitude: edge))
                lines.append(line)
                line = [MapPoint(latitude: latitude, longitude: -edge)]
            }
            line.append(to)
        }
        if line.count > 1 { lines.append(line) }
        return lines
    }

    /// Points every `spacing` degrees of latitude along the way, only inside the box around `center`.
    static func dots(along points: [MapPoint], spacing: Double, center: MapPoint, latitudeReach: Double, longitudeReach: Double) -> [MapPoint] {
        guard spacing > 0 else { return [] }
        let narrowing = max(0.05, cos(center.latitude * .pi / 180))
        var dots: [MapPoint] = []
        // The same way walked twice has its dots only once.
        var seen: Set<MapPoint> = []
        for (from, to) in zip(points, points.dropFirst()) {
            let dLat = to.latitude - from.latitude, dLon = (to.longitude - from.longitude).remainder(dividingBy: 360)
            // On the center's side of the 180th meridian.
            let fromLongitude = center.longitude + (from.longitude - center.longitude).remainder(dividingBy: 360)
            // The part of this leg inside the box, as shares of its length.
            var start = 0.0, end = 1.0
            for (origin, delta, middle, reach) in [(from.latitude, dLat, center.latitude, latitudeReach),
                                                   (fromLongitude, dLon, center.longitude, longitudeReach)] {
                if delta == 0 {
                    if abs(origin - middle) > reach { end = -1 }
                    continue
                }
                let a = (middle - reach - origin) / delta, b = (middle + reach - origin) / delta
                start = max(start, min(a, b))
                end = min(end, max(a, b))
            }
            let length = (dLat * dLat + dLon * dLon * narrowing * narrowing).squareRoot()
            guard start < end, length > spacing else { continue }
            // Counted from the leg's own start, so the dots stay where they are while the map moves.
            let step = spacing / length
            var index = max(1, (start / step).rounded(.up))
            while index * step <= min(end, 1 - step / 2) {
                if dots.count == maxDots { return dots }
                let dot = MapPoint(latitude: from.latitude + dLat * index * step, longitude: (from.longitude + dLon * index * step).remainder(dividingBy: 360))
                if seen.insert(dot).inserted { dots.append(dot) }
                index += 1
            }
        }
        return dots
    }
}

/// Postcards close together on the screen become one pin with a count, and the map never shows more than 30 pins.
enum PinStacker {
    struct Pin: Identifiable, Equatable {
        var id: String
        var point: MapPoint
        /// The newest postcard first.
        var postcards: [SharedPostcard]
        var count: Int { postcards.count }
    }

    static let maxPins = 30

    /// Things of one block of the map, with the middle of where they are.
    struct Cell<Item>: Identifiable {
        var id: String
        var point: MapPoint
        var items: [Item]
    }

    /// Groups things into blocks of `cellDegrees` degrees of latitude (and as wide as they are tall).
    static func cells<Item>(_ items: [Item], cellDegrees: Double, point: (Item) -> MapPoint) -> [Cell<Item>] {
        let step = max(cellDegrees, 0.0001)
        var groups: [String: [Item]] = [:]
        var keys: [String] = []
        for item in items {
            let place = point(item)
            // One column width for the whole row, so its blocks line up.
            let row = (place.latitude / step).rounded(.down)
            let lonStep = step / max(0.05, cos((row + 0.5) * step * .pi / 180))
            let key = "\(Int(row)):\(Int((place.longitude / lonStep).rounded(.down)))"
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(item)
        }
        return keys.map { key in
            let group = groups[key] ?? []
            let points = group.map(point)
            return Cell(id: key, point: MapPoint(latitude: points.map(\.latitude).reduce(0, +) / Double(points.count),
                                                 longitude: points.map(\.longitude).reduce(0, +) / Double(points.count)), items: group)
        }
    }

    enum Side { case none, left, right }

    /// The person's own pins and everyone else's are stacked apart, so one of each can want the same spot. The two
    /// then stand side by side, the own one on the side it already lies on. Spans are those of the map on screen.
    static func side(of point: MapPoint, own: Bool, others: [MapPoint], latitudeSpan: Double, longitudeSpan: Double) -> Side {
        // Shares of an iPhone's screen that one pin (56 pt) takes.
        let width = longitudeSpan * 0.15, height = latitudeSpan * 0.07
        let covering = others.filter { abs($0.longitude - point.longitude) < width && abs($0.latitude - point.latitude) < height }
        guard let other = covering.min(by: { abs($0.longitude - point.longitude) < abs($1.longitude - point.longitude) }) else { return .none }
        if point.longitude == other.longitude { return own ? .right : .left }
        return point.longitude > other.longitude ? .right : .left
    }

    /// `cellDegrees`: how many degrees of latitude one pin covers at this zoom (about a seventh of the span works well).
    static func stack(_ postcards: [SharedPostcard], cellDegrees: Double) -> [Pin] {
        let pins = cells(postcards, cellDegrees: cellDegrees, point: \.point).map { cell in
            Pin(id: cell.id, point: cell.point, postcards: cell.items.sorted { $0.taken > $1.taken })
        }
        return Array(pins.sorted { ($0.count, $0.id) > ($1.count, $1.id) }.prefix(maxPins))
    }
}

/// Reports: a postcard someone reported disappears for them at once; after three reports it is hidden for everyone
/// until it has been looked at (within 24 hours).
enum ReportRules {
    static let autoHideAt = 3

    enum Reason: String, Codable, CaseIterable {
        case unpleasant, personal, spam, wrongPlace, other
    }

    static func isHidden(reports: Int) -> Bool { reports >= autoHideAt }
}
