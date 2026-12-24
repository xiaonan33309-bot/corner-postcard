import CoreLocation
import Foundation
import ImageIO

/// Where the phone is while the camera is open, so each check-in can remember its place. Asks for
/// "while using the app" access the first time the camera opens; nothing is sent anywhere by this class.
@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Problem: LocalizedError {
        case denied
        var errorDescription: String? { String(localized: "没有定位权限，地图不知道你在哪里。可以在「设置」里允许。") }
    }

    private let manager = CLLocationManager()
    private var latest: CLLocation?
    /// The newest position, published so the map can centre on it when it first arrives.
    @Published private(set) var fix: GeoPoint?
    /// The person said no to location (or it is restricted): the map starts from the busiest city instead.
    @Published private(set) var denied = false
    /// Which way the phone points, while the map is open.
    let heading = PhoneHeading()
    /// Who wants positions now: the map and the camera overlap for a moment when one screen replaces the other, so
    /// one leaving must not stop the other's updates.
    enum Client { case map, camera }
    private var clients: Set<Client> = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 30
        manager.headingFilter = 3
    }

    /// Starts following the position. With `askIfNeeded` false it never shows the permission prompt: the
    /// camera opens without one covering the picture, and asks once the first photo is taken.
    func start(for client: Client, askIfNeeded: Bool = true) {
        clients.insert(client)
        updateHeading()
        switch manager.authorizationStatus {
        case .notDetermined:
            if askIfNeeded { manager.requestWhenInUseAuthorization() }
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            denied = true
        }
    }

    func stop(for client: Client) {
        clients.remove(client)
        updateHeading()
        guard clients.isEmpty else { return }
        manager.stopUpdatingLocation()
    }

    /// In UI tests the sample street is "taken" here, so the screens that need a place can be seen.
    static let testPoint: GeoPoint? = ProcessInfo.processInfo.arguments.contains("-corner-postcard-ui-tests")
        ? GeoPoint(latitude: 31.2304, longitude: 121.4737) : nil

    /// The last fix if it is recent and close enough to name a street.
    var current: GeoPoint? {
        guard let location = latest ?? manager.location,
              location.horizontalAccuracy >= 0, location.horizontalAccuracy < 500,
              abs(location.timestamp.timeIntervalSinceNow) < 10 * 60 else { return nil }
        return GeoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.denied = status == .denied || status == .restricted
            guard !self.clients.isEmpty, status == .authorizedWhenInUse || status == .authorizedAlways else { return }
            self.manager.startUpdatingLocation()
            self.updateHeading()
        }
    }

    /// Only the map shows the direction, and only with the person's position to show it at.
    private func updateHeading() {
        if let fixed = Self.testHeading { return heading.degrees = fixed }
        let allowed = manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        if clients.contains(.map), allowed, CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        } else {
            manager.stopUpdatingHeading()
            heading.degrees = nil
        }
    }

    /// The simulator has no compass; UI tests say where they look: -map-test-heading 60
    private static let testHeading: Double? = testPoint == nil ? nil
        : UserDefaults.standard.string(forKey: "map-test-heading").flatMap(Double.init)

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // Negative: not known. True north needs a position; magnetic north is close enough until there is one.
        guard newHeading.headingAccuracy >= 0 else { return }
        let degrees = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in
            guard self.clients.contains(.map) else { return }
            self.heading.degrees = degrees
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in
            self.latest = last
            if last.horizontalAccuracy >= 0, last.horizontalAccuracy < 1_000 {
                self.fix = GeoPoint(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

enum PlaceFinder {
    /// The GPS position stored in an imported photo, if it has one.
    static func location(inPhoto data: Data) -> GeoPoint? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
              let longitude = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() == "S"
        let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() == "W"
        let point = GeoPoint(latitude: south ? -latitude : latitude, longitude: west ? -longitude : longitude)
        guard abs(point.latitude) <= 90, abs(point.longitude) <= 180, point != GeoPoint(latitude: 0, longitude: 0) else { return nil }
        return point
    }

    /// The place printed on a postcard: city, district and street, or a named place (a park, a station) instead of the
    /// street, as an address is written: "上海市 徐汇区 武康路", "世田谷区 中町1丁目", "Rue de Rivoli, Paris".
    /// Never the house number: a postcard says which street, not which door.
    static func detailedName(name: String?, thoroughfare: String?, subLocality: String?, locality: String?,
                             county: String? = nil, administrativeArea: String?) -> String? {
        let clean = { (value: String?) -> String? in
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let region = clean(administrativeArea)
        // For some Chinese streets the city's district is only given one level up, where other countries have counties.
        let district = clean(subLocality) ?? clean(county).flatMap { "区區县".contains($0.last ?? " ") ? $0 : nil }
        let city = clean(locality) ?? region
        // Japanese addresses have blocks instead of streets; the geocoder may give the block only with the house number.
        let street = block(in: clean(name), without: [region, city]) ?? block(in: clean(thoroughfare), without: [region, city])
            ?? clean(thoroughfare)
        // A named place reads better than a street; a house address, or the district's own name again, does not.
        var spot = street
        if let name = clean(name), name.rangeOfCharacter(from: .decimalDigits) == nil, ![region, city, district].contains(name),
           street?.hasPrefix(name) != true {
            spot = name
        }
        let all = [city, district, spot].compactMap { $0 }
        guard let last = all.last else { return nil }
        guard all.joined().range(of: "[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}]", options: .regularExpression) != nil else {
            // Smallest first, and without the district, which would make it too long for a card.
            guard let city, city != last else { return last }
            return last + ", " + city
        }
        // Largest first, leaving out what the next part already says.
        var parts: [String] = []
        for (index, part) in all.enumerated() where !all[(index + 1)...].contains(where: { $0.contains(part) }) {
            parts.append(part)
        }
        return parts.joined(separator: " ")
    }

    /// "中町1丁目" from "東京都世田谷区中町1丁目5-3".
    private static func block(in address: String?, without areas: [String?]) -> String? {
        guard var address, let end = address.range(of: "[0-9０-９一二三四五六七八九十]+丁目", options: .regularExpression)?.upperBound else { return nil }
        address = String(address[..<end])
        for area in areas.compactMap({ $0 }) where address.hasPrefix(area) && address != area {
            address = String(address.dropFirst(area.count))
        }
        return address
    }

    enum Lookup: Equatable {
        case found(String)
        /// The geocoder answered, but this spot has no name worth printing.
        case nothingThere
        /// No network, or the geocoder is throttling us: stop and try later.
        case unreachable
    }

    /// Asks Apple's geocoder for a street name. Needs a network connection.
    static func name(for point: GeoPoint) async -> Lookup {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let placemarks: [CLPlacemark]
        do {
            placemarks = try await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: .current)
        } catch {
            return lookup(for: error)
        }
        guard let placemark = placemarks.first,
              let name = detailedName(name: placemark.name, thoroughfare: placemark.thoroughfare,
                                      subLocality: placemark.subLocality, locality: placemark.locality,
                                      county: placemark.subAdministrativeArea,
                                      administrativeArea: placemark.administrativeArea) else {
            return .nothingThere
        }
        return .found(name)
    }

    /// Only the city a point is in, for postcards shared 只到城市: never the street. Nil when it can't be looked up.
    static func city(for point: GeoPoint) async -> String? {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: .current).first
        return [placemark?.locality, placemark?.administrativeArea, placemark?.country].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// When an imported photo was taken, if it says so.
    static func date(inPhoto data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        return date(fromEXIF: text)
    }

    /// "2026:12:21 16:05:30", in the phone's time zone: the clock on the photo is what the postmark should show.
    static func date(fromEXIF text: String, timeZone: TimeZone = .current, now: Date = Date()) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: text), date <= now.addingTimeInterval(86_400),
              date.timeIntervalSince1970 > -4_000_000_000 else { return nil }
        return date
    }

    /// A geocoder error that is about this spot lets the others go on; anything else stops the batch.
    static func lookup(for error: Error) -> Lookup {
        if let code = (error as? CLError)?.code, code == .geocodeFoundNoResult || code == .geocodeFoundPartialResult {
            return .nothingThere
        }
        return .unreachable
    }
}
