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
