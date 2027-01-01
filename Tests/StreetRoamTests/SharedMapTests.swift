import XCTest
@testable import StreetRoam

final class SharedMapTests: XCTestCase {
    // MARK: Traveller number

    func testNumberUsesOnlyReadableCharacters() {
        for index in 0 ..< 500 {
            let code = TravellerNumber.make(vendorID: "vendor-\(index)", firstOpen: Date(timeIntervalSince1970: Double(index)),
                                            random: [UInt8(index % 256), 7, 9])
            XCTAssertEqual(code.count, 8)
            XCTAssertTrue(code.allSatisfy { TravellerNumber.alphabet.contains($0) }, code)
            for banned in "01ILOU" { XCTAssertFalse(code.contains(banned), code) }
        }
    }

    func testNumberDependsOnEverySeedPart() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let base = TravellerNumber.make(vendorID: "A", firstOpen: date, random: [1])
        XCTAssertEqual(base, TravellerNumber.make(vendorID: "A", firstOpen: date, random: [1]))
        XCTAssertNotEqual(base, TravellerNumber.make(vendorID: "B", firstOpen: date, random: [1]))
        XCTAssertNotEqual(base, TravellerNumber.make(vendorID: "A", firstOpen: date.addingTimeInterval(1), random: [1]))
        XCTAssertNotEqual(base, TravellerNumber.make(vendorID: "A", firstOpen: date, random: [2]))
    }

    func testNumbersRarelyCollide() {
        var seen = Set<String>()
        for index in 0 ..< 20_000 {
            seen.insert(TravellerNumber.make(vendorID: "same-phone", firstOpen: Date(timeIntervalSince1970: 0),
                                             random: withUnsafeBytes(of: UInt32(index)) { Array($0) }))
        }
        XCTAssertEqual(seen.count, 20_000)
    }

    func testNumberFormatAndParse() {
        XCTAssertEqual(TravellerNumber.formatted("7K3M9Q2D"), "SC·7K3M-9Q2D")
        XCTAssertEqual(TravellerNumber.parse("SC·7K3M-9Q2D"), "7K3M9Q2D")
        XCTAssertEqual(TravellerNumber.parse("sc 7k3m 9q2d"), "7K3M9Q2D")
        XCTAssertNil(TravellerNumber.parse("SC·7K3M-9Q2"))
        XCTAssertNil(TravellerNumber.parse("SC·7K3M-9Q2O"), "O is not in the alphabet")
    }

    // MARK: Nicknames and words

    func testNicknameRules() {
        XCTAssertEqual(TravellerName.problem(with: "  "), .empty)
        XCTAssertNil(TravellerName.problem(with: "小满"))
        XCTAssertNil(TravellerName.problem(with: String(repeating: "风", count: 12)))
        XCTAssertEqual(TravellerName.problem(with: String(repeating: "风", count: 13)), .tooLong)
        XCTAssertEqual(TravellerName.problem(with: "f u c k"), .blocked)
        XCTAssertEqual(TravellerName.cleaned(" 晚\n风 "), "晚 风")
        XCTAssertEqual(TravellerName.initial(of: "wren"), "W")
        XCTAssertEqual(TravellerName.initial(of: "小满"), "小")
    }

    func testRandomNicknamesAreAllowed() {
        for name in TravellerName.chineseNames + TravellerName.latinNames {
            XCTAssertNil(TravellerName.problem(with: name), name)
        }
        var generator = SystemRandomNumberGenerator()
        XCTAssertNotEqual(TravellerName.random(chinese: true, avoiding: "小满", using: &generator), "小满")
    }

    func testFilterCatchesContactDetails() {
        XCTAssertTrue(ContentFilter.isBlocked("加我微信"))
        XCTAssertTrue(ContentFilter.isBlocked("call 138 0013 8000"))
        XCTAssertTrue(ContentFilter.isBlocked("see www.example.com"))
        XCTAssertFalse(ContentFilter.isBlocked("路灯一盏盏亮了，2026.12.21"))
        XCTAssertFalse(ContentFilter.isBlocked("五号站台"))
    }

    func testFilterLeavesOrdinaryWordsAlone() {
        for text in ["妈妈的味道", "桜ばかり", "Dickens Street", "一起去看微风", "2026.12.21 18:30", "新宿区3-14-1"] {
            XCTAssertFalse(ContentFilter.isBlocked(text), text)
        }
        for text in ["me@example.com", "加V：abc123", "微 信 abc", "去死吧"] {
            XCTAssertTrue(ContentFilter.isBlocked(text), text)
        }
    }

    /// The pictures everyone sees in the app must pass the check that guards the map.
    func testPictureCheckRunsAndLetsStreetsThrough() async throws {
        for sample in SamplePostcard.all {
            let art = try XCTUnwrap(sample.art?.cgImage, sample.id)
            let score = try XCTUnwrap(PictureCheck.unfitness(of: art), "the check must run")
            XCTAssertLessThan(score, PictureCheck.limit / 2, sample.id)
        }
        let nothing = await PictureCheck.isFit(drawing: nil, photo: nil)
        XCTAssertFalse(nothing, "a picture that can't be checked does not go up")
    }

    // MARK: Traveller card

    @MainActor
    func testTheOlderCardWinsBetweenTwoPhones() {
        let old = Traveller(nickname: "小满", code: "7K3M9Q2D", issued: Date(timeIntervalSince1970: 100))
        let new = Traveller(nickname: "晚风", code: "H4TW8NXC", issued: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(TravellerStore.merged(own: new, cloud: old, cloudIsNews: true), old)
        XCTAssertEqual(TravellerStore.merged(own: old, cloud: new, cloudIsNews: true), old)
        XCTAssertEqual(TravellerStore.merged(own: nil, cloud: new, cloudIsNews: false), new)
        var renamed = old
        renamed.nickname = "南风"
        XCTAssertEqual(TravellerStore.merged(own: old, cloud: renamed, cloudIsNews: true), renamed, "renamed on another phone")
        XCTAssertEqual(TravellerStore.merged(own: renamed, cloud: old, cloudIsNews: false), renamed, "renamed here")
    }

    // MARK: The map's own state

    private final class FakeService: SharedMapService {
        var isLive: Bool { true }
        var all: [SharedPostcard] = []
        var own: [SharedPostcard] = []
        var asked: [Double] = []
        var offline = false
        var renamed: [String] = []
        var unregistered: [String] = []
        func postcards(near center: MapPoint, radius: Double) async throws -> [SharedPostcard] {
            asked.append(radius)
            if offline { throw SharedMapError.unavailable }
            return all.filter { center.distance(to: $0.point) <= radius }
        }
        func postcard(_ id: String) async throws -> SharedPostcard? { all.first { $0.id == id } }
        func mine() async throws -> [SharedPostcard] { own }
        func publish(_ upload: SharedUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> SharedPostcard { throw SharedMapError.unavailable }
        func withdraw(_ id: String) async throws {
            if offline { throw SharedMapError.unavailable }
            own.removeAll { $0.id == id }
        }
        func report(_ id: String, reason: ReportRules.Reason) async throws { if offline { throw SharedMapError.unavailable } }
        func rename(_ ids: [String], to nickname: String) async throws { renamed += ids }
        func isTaken(code: String) async -> Bool { false }
        func register(_ traveller: Traveller) async -> Bool { true }
        func unregister(_ traveller: Traveller) async throws { unregistered.append(traveller.code) }
    }

    private func shared(_ id: String, _ lat: Double, _ lon: Double) -> SharedPostcard {
        SharedPostcard(id: id, nickname: "n", code: "7K3M9Q2D", place: "", point: MapPoint(latitude: lat, longitude: lon),
                       taken: Date(timeIntervalSince1970: 1), layout: "scenic", aspect: 1.5)
    }

    @MainActor
    private func mapModel(_ service: FakeService) -> SharedMapModel {
        SharedMapModel(service: service, defaults: UserDefaults(suiteName: UUID().uuidString)!)
    }

    func testTheWayToTheMapOnlyGoesForward() {
        let stages: [PublishStage] = [.checking, .preparing, .uploading(0), .uploading(0.5), .uploading(1), .arrived]
        let way = stages.map(\.fraction)
        XCTAssertEqual(way, way.sorted())
        XCTAssertEqual(way.last, 1)
        XCTAssertLessThan(PublishStage.uploading(7).fraction, 1, "only there once the server says so")
    }

    @MainActor
    func testDeletingTheTravellerTakesEverythingOffTheMap() async throws {
        let service = FakeService()
        service.own = [shared("a", 31, 121), shared("b", 31.2, 121)]
        let traveller = Traveller(nickname: "n", code: "7K3M9Q2D", issued: Date(timeIntervalSince1970: 1))
        let map = mapModel(service)
        service.offline = true
        do {
            try await map.forget(traveller)
            XCTFail("the number must not be given back while postcards are still up")
        } catch {}
        XCTAssertEqual(service.unregistered, [])
        service.offline = false
        try await map.forget(traveller)
        XCTAssertTrue(service.own.isEmpty)
        XCTAssertEqual(service.unregistered, ["7K3M9Q2D"])
        XCTAssertTrue(map.published.isEmpty)
    }

    @MainActor
    func testWithNobodyInReachTheMapGoesToTheClosestCorner() async {
        let service = FakeService()
        service.all = [shared("paris", 48.85, 2.35), shared("york", 40.71, -74.0)]
        let map = mapModel(service)
        let tokyo = MapPoint(latitude: 35.68, longitude: 139.76)
        await map.load(around: tokyo)
        XCTAssertEqual(service.asked, [AutoRange.country, AutoRange.world])
        XCTAssertTrue(map.elsewhere)
        XCTAssertEqual(map.center, service.all[0].point)
        // The locate button stays with the person all the same.
        await map.refit(around: tokyo)
        XCTAssertFalse(map.elsewhere)
        XCTAssertEqual(map.center, tokyo)
    }

    @MainActor
    func testAnOfflineMapSaysSoAndKeepsReportsForLater() async {
        let service = FakeService()
        service.offline = true
        let map = mapModel(service)
        await map.load(around: MapPoint(latitude: 35, longitude: 135))
        XCTAssertTrue(map.failed)
        let sent = await map.report(shared("a", 35, 135), reason: .spam)
        XCTAssertFalse(sent)
        XCTAssertTrue(map.reported.contains("a"), "hidden here at once")
        service.offline = false
        await map.load(around: MapPoint(latitude: 35, longitude: 135))
        XCTAssertFalse(map.failed)
    }

    @MainActor
    func testPostcardsUpBeforeAReinstallCanStillBeWithdrawn() async throws {
        let service = FakeService()
        let id = UUID().uuidString
        var hidden = shared(UUID().uuidString, 35, 135)
        hidden.removed = true
        service.own = [shared(id, 35, 135), hidden]
        let map = mapModel(service)
        await map.recoverPublished()
        XCTAssertEqual(Set(map.published.map(\.id)), [id, hidden.id])
        XCTAssertEqual(map.published.first { $0.id == hidden.id }?.shared.removed, true)
        await map.rename(to: "晚风")
        XCTAssertEqual(service.renamed.count, 2)
        try await map.withdrawAll()
        XCTAssertTrue(map.published.isEmpty)
        XCTAssertTrue(service.own.isEmpty)
    }

    @MainActor
    func testPublishedPostcardsComeInMonthsAndSeveralCanBeWithdrawn() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = [(2026, 11, 30), (2026, 12, 25), (2025, 12, 31), (2026, 12, 27)]
        let service = FakeService()
        service.own = days.map { year, month, day in
            var postcard = shared(UUID().uuidString, 35, 135)
            postcard.taken = calendar.date(from: DateComponents(year: year, month: month, day: day))!
            return postcard
        }
        let map = mapModel(service)
        await map.recoverPublished()
        let months = PublishedMonth.group(map.published, calendar: calendar)
        XCTAssertEqual(months.map(\.entries.count), [2, 1, 1])
        XCTAssertEqual(months.flatMap(\.entries).map { calendar.component(.day, from: $0.shared.taken) }, [27, 25, 30, 31])
        // A page of them: the newest, and the month still says how many it has in all.
        let page = PublishedMonth.group(map.published, limit: 1, calendar: calendar)
        XCTAssertEqual(page.map(\.entries.count), [1])
        XCTAssertEqual(page.map(\.count), [2])
        XCTAssertEqual(page[0].entries[0], months[0].entries[0])
        XCTAssertEqual(PublishedMonth.group(map.published, limit: 20, calendar: calendar), months)
        try await map.withdrawAll(months[0].entries)
        XCTAssertEqual(Set(map.published.map(\.id)), Set(months.dropFirst().flatMap(\.entries).map(\.id)))
        XCTAssertEqual(service.own.count, 2)
    }

    func testSupportPagesFollowTheAppLanguage() {
        XCTAssertEqual(SupportSite.page("privacy/", language: "zh-Hans").absoluteString,
                       "https://xiaonan33309-bot.github.io/streetroam-support/zh-hans/privacy/")
        XCTAssertEqual(SupportSite.page("support/", language: "en").absoluteString,
                       "https://xiaonan33309-bot.github.io/streetroam-support/support/")
    }

    // MARK: Coarse places

    func testBlockPrecisionStaysInsideItsGridCell() {
        let real = MapPoint(latitude: 31.2195, longitude: 121.4440)
        let corners = [(0.0, 0.0), (1.0, 1.0), (0.0, 1.0), (0.5, 0.5)]
        let points = corners.map { Coarsening.coarse(real, precision: .block, jitter: $0) }
        for point in points {
            // Within the 300 m cell around the real point: never more than one cell diagonal away.
            XCTAssertLessThan(real.distance(to: point), 300 * 1.5)
        }
        // Different jitter, different spot: the exact place cannot be read back.
        XCTAssertGreaterThan(points[0].distance(to: points[1]), 100)
    }

    func testCityPrecisionHidesTheStreet() {
        let a = MapPoint(latitude: 31.2195, longitude: 121.4440)
        let b = MapPoint(latitude: 31.2210, longitude: 121.4460)
        let jitter = (0.3, 0.6)
        // Two places 250 m apart land on the same city point.
        XCTAssertEqual(Coarsening.coarse(a, precision: .city, jitter: jitter),
                       Coarsening.coarse(b, precision: .city, jitter: jitter))
    }

    // MARK: Auto range

    func testRangeIsSmallWhereThereAreManyPostcards() {
        let center = MapPoint(latitude: 35.0, longitude: 135.0)
        let close = (0 ..< 10).map { MapPoint(latitude: 35.0 + Double($0) * 0.0003, longitude: 135.0) }
        XCTAssertEqual(AutoRange.radius(around: center, postcards: close), 500)
    }

    func testRangeGrowsUntilEightPostcards() {
        let center = MapPoint(latitude: 35.0, longitude: 135.0)
        // Seven nearby, the eighth about 30 km away: the 50 km step is the first with eight.
        var points = (0 ..< 7).map { MapPoint(latitude: 35.0 + Double($0) * 0.0005, longitude: 135.0) }
        points.append(MapPoint(latitude: 35.27, longitude: 135.0))
        XCTAssertEqual(AutoRange.radius(around: center, postcards: points), 50_000)
        XCTAssertEqual(AutoRange.radius(around: center, postcards: []), 20_000_000)
        // While the whole map holds fewer than eight, the range just fits them all.
        XCTAssertEqual(AutoRange.radius(around: center, postcards: [MapPoint(latitude: 35.03, longitude: 135.0)]), 5_000)
    }

    func testRangeLabels() {
        XCTAssertEqual(AutoRange.label(for: 500), .metres(500))
        XCTAssertEqual(AutoRange.label(for: 2_000), .kilometres(2))
        XCTAssertEqual(AutoRange.label(for: 1_000_000), .country)
        XCTAssertEqual(AutoRange.label(for: 20_000_000), .world)
    }

    func testBusiestPlaceWithoutLocation() {
        let tokyo = (0 ..< 5).map { MapPoint(latitude: 35.68 + Double($0) * 0.001, longitude: 139.76) }
        let paris = (0 ..< 2).map { MapPoint(latitude: 48.85, longitude: 2.35 + Double($0) * 0.001) }
        let busiest = AutoRange.busiest(tokyo + paris)
        XCTAssertEqual(busiest?.latitude ?? 0, 35.682, accuracy: 0.01)
        XCTAssertNil(AutoRange.busiest([]))
    }

    // MARK: 3D

    func testTheMapStandsUpCloseToTheStreetsAndDoesNotFlicker() {
        XCTAssertTrue(StreetView3D.isOn(distance: 1_000, before: false))
        XCTAssertFalse(StreetView3D.isOn(distance: 50_000, before: true))
        XCTAssertFalse(StreetView3D.isOn(distance: 7_000, before: false), "between the two it stays as it was")
        XCTAssertTrue(StreetView3D.isOn(distance: 7_000, before: true))
        // The closest automatic range, 500 m around the person, opens in 3D; 5 km opens flat.
        let ground = GroundView()
        func opens(_ radius: Double) -> Bool {
            let span = radius * 2.4 / 111_320
            let distance = ground.distance(latitudeSpan: span, longitudeSpan: span / cos(35 * .pi / 180), latitude: 35)
            return StreetView3D.isOn(distance: distance, before: false)
        }
        XCTAssertTrue(opens(500))
        XCTAssertFalse(opens(5_000))
    }

    func testGroundViewKeepsTheSameZoomThereAndBack() {
        var ground = GroundView()
        ground.learn(distance: 10_000, latitude: 60, latitudeSpan: 6_000 / 111_320, longitudeSpan: 6_000 / 111_320)
        XCTAssertEqual(ground.scale, 0.6, accuracy: 0.001)
        XCTAssertEqual(ground.aspect, 0.5, accuracy: 0.001)
        let spans = ground.spans(distance: 2_000, latitude: 60)
        XCTAssertEqual(ground.distance(latitudeSpan: spans.latitude, longitudeSpan: spans.longitude, latitude: 60), 2_000, accuracy: 0.1)
        ground.learn(distance: 10_000_000, latitude: 0, latitudeSpan: 120, longitudeSpan: 160)
        XCTAssertEqual(ground.scale, 0.6, accuracy: 0.001, "the round earth teaches nothing about streets")
    }

    func testATurnedMapIsReadAsItLiesOnTheScreen() {
        let center = MapPoint(latitude: 60, longitude: 10), east = MapPoint(latitude: 60, longitude: 10.02)
        XCTAssertEqual(GroundView.turned(east, around: center, heading: 0), east)
        // Looking east, what lies east is up the screen; a degree of longitude is half as long there.
        let ahead = GroundView.turned(east, around: center, heading: 90)
        XCTAssertEqual(ahead.latitude, 60.01, accuracy: 0.0001)
        XCTAssertEqual(ahead.longitude, 10, accuracy: 0.0001)
        let behind = GroundView.turned(east, around: center, heading: 270)
        XCTAssertEqual(behind.latitude, 59.99, accuracy: 0.0001)
        // Looking east, north is on the left.
        let north = GroundView.turned(MapPoint(latitude: 60.01, longitude: 10), around: center, heading: 90)
        XCTAssertEqual(north.longitude, 9.98, accuracy: 0.0001)
    }

    func testRoutesAreOnFootWhenCloseAndFitTheFreePartOfTheScreen() {
        XCTAssertEqual(RouteRules.modes(distance: 800), [.walk, .drive])
        XCTAssertEqual(RouteRules.modes(distance: 30_000), [.drive])
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(RouteRules.time(5, locale: english), RouteRules.time(60, locale: english), "never zero minutes")
        XCTAssertTrue(RouteRules.time(3_900, locale: english).contains("5"))
        let frame = RouteRules.frame(south: 35.65, north: 35.67, west: 139.74, east: 139.75, aspect: 0.46)
        let top = frame.center.latitude + frame.latitudeSpan / 2, bottom = frame.center.latitude - frame.latitudeSpan / 2
        XCTAssertLessThan(35.67, top - frame.latitudeSpan * 0.1, "clear of the bar at the top")
        XCTAssertGreaterThan(35.65, bottom + frame.latitudeSpan * 0.3, "clear of the card at the bottom")
        XCTAssertGreaterThan(frame.longitudeSpan, 0.01)
        XCTAssertEqual(RouteRules.frame(south: -80, north: 80, west: -170, east: 170, aspect: 0.46).latitudeSpan, 150)
    }

    func testFootstepDotsStayInTheBoxAndInPlace() {
        // A long way through the screen: dots only where the map looks.
        let way = [MapPoint(latitude: 30, longitude: 121), MapPoint(latitude: 32, longitude: 121)]
        let center = MapPoint(latitude: 31, longitude: 121)
        let dots = Footsteps.dots(along: way, spacing: 0.001, center: center, latitudeReach: 0.01, longitudeReach: 0.01)
        XCTAssertGreaterThan(dots.count, 15)
        XCTAssertTrue(dots.allSatisfy { abs($0.latitude - 31) <= 0.0101 })
        let moved = Footsteps.dots(along: way, spacing: 0.001, center: MapPoint(latitude: 31.005, longitude: 121),
                                   latitudeReach: 0.01, longitudeReach: 0.01)
        XCTAssertGreaterThan(Set(dots).intersection(moved).count, 10, "the dots do not slide while the map moves")
        XCTAssertEqual(Footsteps.dots(along: way + way.reversed(), spacing: 0.00001, center: center,
                                      latitudeReach: 0.01, longitudeReach: 0.01).count, Footsteps.maxDots)
        XCTAssertTrue(Footsteps.dots(along: way, spacing: 0.001, center: MapPoint(latitude: 31, longitude: 125),
                                     latitudeReach: 0.01, longitudeReach: 0.01).isEmpty)
        XCTAssertTrue(Footsteps.dots(along: [center, center], spacing: 0.001, center: center,
                                     latitudeReach: 0.01, longitudeReach: 0.01).isEmpty)
    }

    func testOwnCardsAreFramedTheShortWayAroundTheEarth() throws {
        XCTAssertNil(OwnRange.frame([]))
        let tokyo = MapPoint(latitude: 35.68, longitude: 139.76), osaka = MapPoint(latitude: 34.69, longitude: 135.50)
        let sanFrancisco = MapPoint(latitude: 37.79, longitude: -122.41)
        let honolulu = MapPoint(latitude: 21.31, longitude: -157.86), auckland = MapPoint(latitude: -36.85, longitude: 174.76)

        let one = try XCTUnwrap(OwnRange.frame([tokyo]))
        XCTAssertEqual(one.center.longitude, 139.76, accuracy: 0.0001)
        XCTAssertEqual(one.longitudeSpan, 0.02)

        // Over the 180th meridian, on one screen.
        let pacific = try XCTUnwrap(OwnRange.frame([tokyo, honolulu]))
        XCTAssertEqual(pacific.center.longitude, 170.95, accuracy: 0.01)
        XCTAssertEqual(pacific.longitudeSpan, 62.38 * 1.4, accuracy: 0.01)
        let wrapped = try XCTUnwrap(OwnRange.frame([auckland, honolulu]))
        XCTAssertEqual(wrapped.center.longitude, -171.55, accuracy: 0.01)

        // Too far apart for one screen: where most of them are, never the empty middle.
        let most = try XCTUnwrap(OwnRange.frame([tokyo, osaka, sanFrancisco]))
        XCTAssertEqual(most.center.longitude, 137.63, accuracy: 0.01)
        XCTAssertEqual(most.longitudeSpan, 4.26 * 1.4, accuracy: 0.01)
        // As many on both sides: the newest.
        XCTAssertEqual(try XCTUnwrap(OwnRange.frame([tokyo, sanFrancisco])).center.longitude, -122.41, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(OwnRange.frame([sanFrancisco, tokyo])).center.longitude, 139.76, accuracy: 0.01)
    }

    func testOwnCardsAreGroupedByTheCityTheyAreIn() {
        let tokyo = MapPoint(latitude: 35.68, longitude: 139.76), yokohama = MapPoint(latitude: 35.44, longitude: 139.64)
        let osaka = MapPoint(latitude: 34.69, longitude: 135.50), sanFrancisco = MapPoint(latitude: 37.79, longitude: -122.41)
        XCTAssertEqual(OwnAreas.groups([]), [])
        XCTAssertEqual(OwnAreas.groups([tokyo, osaka, sanFrancisco, yokohama]), [[3, 0], [2], [1]], "the last place first")

        XCTAssertEqual(OwnAreas.city(in: "上海市 徐汇区 武康路"), "上海市")
        XCTAssertEqual(OwnAreas.city(in: "世田谷区 中町1丁目"), "世田谷区")
        XCTAssertEqual(OwnAreas.city(in: "Rue de Rivoli, Paris"), "Paris")
        XCTAssertEqual(OwnAreas.city(in: "San Francisco 联合广场"), "San Francisco")
        XCTAssertEqual(OwnAreas.city(in: "San Francisco"), "San Francisco")
        XCTAssertEqual(OwnAreas.city(in: ""), "")
        XCTAssertEqual(OwnAreas.name(of: ["横滨市", "", "东京都", "东京都"]), "东京都")
        XCTAssertEqual(OwnAreas.name(of: ["横滨市", "东京都"]), "横滨市", "even: the newest")
        XCTAssertNil(OwnAreas.name(of: [""]))
    }

    func testOwnCardsStayClearOfTheBarsOverTheMap() throws {
        let frame = try XCTUnwrap(OwnRange.frame([MapPoint(latitude: 31, longitude: 121), MapPoint(latitude: 41, longitude: 121)]))
        let top = frame.center.latitude + frame.latitudeSpan / 2, bottom = frame.center.latitude - frame.latitudeSpan / 2
        XCTAssertGreaterThan((top - 41) / frame.latitudeSpan, 0.18)
        XCTAssertGreaterThan((31 - bottom) / frame.latitudeSpan, 0.24)
    }

    func testFootstepsCrossThePacificTheShortWay() {
        let tokyo = MapPoint(latitude: 35, longitude: 140), osaka = MapPoint(latitude: 34, longitude: 135)
        let west = MapPoint(latitude: 38, longitude: -120)
        XCTAssertEqual(Footsteps.lines(along: []), [])
        XCTAssertEqual(Footsteps.lines(along: [tokyo]), [])
        XCTAssertEqual(Footsteps.lines(along: [osaka, tokyo]), [[osaka, tokyo]])
        let lines = Footsteps.lines(along: [osaka, tokyo, west])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first?.count, 3)
        XCTAssertEqual(lines.first?.last?.longitude, 180)
        XCTAssertEqual(lines.last?.first?.longitude, -180)
        XCTAssertEqual(lines.first?.last?.latitude ?? 0, 36.2, accuracy: 0.001)
        XCTAssertEqual(lines.last?.last, west)
        XCTAssertEqual(Footsteps.lines(along: [west, tokyo]).first?.last?.longitude, -180)

        // The dots close up leave the west coast to the west, on either side of the 180th meridian.
        let leg = [tokyo, west]
        for center in [MapPoint(latitude: 36.2, longitude: 180), MapPoint(latitude: 36.2, longitude: -179.999), MapPoint(latitude: 37.985, longitude: -120.5)] {
            let dots = Footsteps.dots(along: leg, spacing: 0.001, center: center, latitudeReach: 0.01, longitudeReach: 0.01)
            XCTAssertGreaterThan(dots.count, 5)
            XCTAssertTrue(dots.allSatisfy { abs(($0.longitude - center.longitude).remainder(dividingBy: 360)) <= 0.0101 })
        }
        XCTAssertTrue(Footsteps.dots(along: leg, spacing: 0.001, center: MapPoint(latitude: 36.5, longitude: 10),
                                     latitudeReach: 5, longitudeReach: 5).isEmpty)
    }

    // MARK: Pins

    func testCloseCardsStackAndPinsAreCapped() {
        func card(_ id: Int, _ lat: Double, _ lon: Double) -> SharedPostcard {
            SharedPostcard(id: "\(id)", nickname: "n", code: "7K3M9Q2D", place: "", point: MapPoint(latitude: lat, longitude: lon),
                           taken: Date(timeIntervalSince1970: Double(id)), layout: "scenic", aspect: 1.5)
        }
        let stacked = PinStacker.stack([card(1, 31.2001, 121.4001), card(2, 31.2002, 121.4002), card(3, 31.5, 121.9)],
                                       cellDegrees: 0.01)
        XCTAssertEqual(stacked.count, 2)
        XCTAssertEqual(stacked.first?.count, 2)
        XCTAssertEqual(stacked.first?.postcards.first?.id, "2", "newest first")
        let many = (0 ..< 100).map { card($0, Double($0), Double($0)) }
        XCTAssertEqual(PinStacker.stack(many, cellDegrees: 0.1).count, PinStacker.maxPins)
    }

    func testAnOwnPinAndAnotherOnTheSameSpotStandSideBySide() {
        let own = MapPoint(latitude: 31.2, longitude: 121.40), other = MapPoint(latitude: 31.2001, longitude: 121.401)
        func side(_ point: MapPoint, own isOwn: Bool, _ others: [MapPoint]) -> PinStacker.Side {
            PinStacker.side(of: point, own: isOwn, others: others, latitudeSpan: 0.1, longitudeSpan: 0.05)
        }
        XCTAssertEqual(side(own, own: true, [other]), .left)
        XCTAssertEqual(side(other, own: false, [own]), .right)
        XCTAssertEqual(side(own, own: true, [own]), .right, "on exactly the same place they still part")
        XCTAssertEqual(side(own, own: false, [own]), .left)
        XCTAssertEqual(side(own, own: true, [MapPoint(latitude: 31.2, longitude: 121.42)]), .none)
    }

    func testReportsHideAfterThree() {
        XCTAssertFalse(ReportRules.isHidden(reports: 2))
        XCTAssertTrue(ReportRules.isHidden(reports: 3))
    }
}
