import MapKit
import SwiftUI
import UIKit

/// Where the app opens: the 街角地图. 世界 shows everyone's postcards around the person, as close as it can while
/// still showing at least eight; 我拍的 shows the person's own check-ins joined by their footsteps (on this phone
/// only). The bar at the bottom: 打卡册, 拍照, 我的.
struct MapHomeScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    @EnvironmentObject private var signature: SignatureStore
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var travellers: TravellerStore
    @EnvironmentObject private var images: MapImages
    /// Observed here so the map centres when the first position arrives.
    @ObservedObject var location: LocationService

    enum Tab: String, CaseIterable, Identifiable {
        case world, mine
        var id: String { rawValue }
        var title: LocalizedStringKey { self == .world ? "世界" : "我拍的" }
    }

    @State private var tab: Tab = .world
    /// Always a region the app chose. `.automatic` would follow the pins, which themselves follow the region.
    @State private var position: MapCameraPosition = .region(Self.startRegion)
    /// The part of the map on screen, for stacking pins and for 附近 once the person has moved the map.
    @State private var region: MKCoordinateRegion?
    /// The region the app last moved the map to. A camera change that ends close to it is the app's own move;
    /// one that ends elsewhere is the person's fingers.
    @State private var fitted: MKCoordinateRegion?
    /// When the app last moved the map; the camera changes that follow are its own until the map has settled there.
    @State private var movedAt: Date?
    @State private var popup: PopupRequest?
    @State private var showingAlbum = false
    @State private var showingMine = false
    @State private var viewer: HomeScreen.ViewerRequest?
    /// The first postcards are in: only then does a late position fix load them again.
    @State private var loadedOnce = false
    @State private var wander: Task<Void, Never>?

    struct PopupRequest: Identifiable, Equatable {
        let id = UUID()
        let postcards: [SharedPostcard]
        var start: String
        /// The person's own uploads, opened from 我的: always shown, and no 举报 on oneself.
        var mine = false
    }

    var body: some View {
        ZStack {
            mapLayer
                .blur(radius: popup == nil ? 0 : 6)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomArea
            }
            .opacity(popup == nil ? 1 : 0)
            if let popup {
                MapPostcardPopup(request: popup) { withAnimation(Motion.settle) { self.popup = nil } }
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96)),
                                            removal: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .letsTouchesThrough)))
                    .zIndex(2)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                QuietToast(text: notice).padding(.bottom, 200).transition(.move(edge: .bottom).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation(Motion.settle) { model.notice = nil }
                    }
            }
        }
        // Under the covers' own undo bars, for a card deleted in the viewer opened from the map.
        .modifier(UndoOverlay())
        .background(Quiet.land.ignoresSafeArea())
        .animation(Motion.settle, value: popup)
        .onAppear {
            if model.albumRequested {
                model.albumRequested = false
                showingAlbum = true
            }
        }
        .task { await open() }
        .onDisappear {
            wander?.cancel()
            location.stop(for: .map)
        }
        .onChange(of: location.fix) { old, new in
            // The first fix after the map opened: centre on the person.
            guard loadedOnce, old == nil, new != nil, !map.manual else { return }
            Task { await reload() }
        }
        .onChange(of: tab) { _, _ in fit() }
        .onChange(of: model.phase) { _, phase in
            if phase != .home {
                showingAlbum = false
                showingMine = false
            }
        }
        .fullScreenCover(isPresented: $showingAlbum) {
            AlbumCover { showingAlbum = false }
                .environmentObject(model)
                .environmentObject(store)
                .environmentObject(signature)
                .environmentObject(map)
                .environmentObject(travellers)
                .environmentObject(images)
        }
        // A sheet, so 我的 also closes with the usual swipe down, not only with its close button.
        .sheet(isPresented: $showingMine) {
            MineScreen { showingMine = false }
                .environmentObject(model)
                .environmentObject(store)
                .environmentObject(signature)
                .environmentObject(map)
                .environmentObject(travellers)
                .environmentObject(images)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(item: $viewer) { request in
            AlbumViewer(ids: request.ids, start: request.start, from: .map)
                .environmentObject(model)
                .environmentObject(store)
                .environmentObject(signature)
                .environmentObject(map)
                .environmentObject(travellers)
                .environmentObject(images)
        }
    }

    // MARK: Map

    /// Before anything is known: the person's part of the world by the phone's clock, from far away.
    private static var startRegion: MKCoordinateRegion {
        let longitude = min(max(Double(TimeZone.current.secondsFromGMT()) / 240, -150), 150)
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 25, longitude: longitude),
                                  span: MKCoordinateSpan(latitudeDelta: 60, longitudeDelta: 60))
    }

    /// UI tests never see the location prompt on the map; the camera still asks after the first photo.
    private static let asksForLocation = !ProcessInfo.processInfo.arguments.contains("-corner-postcard-ui-tests")

    private var userPoint: MapPoint? {
        location.fix.map { MapPoint(latitude: $0.latitude, longitude: $0.longitude) }
    }

    private var ownPoints: [MapPoint] {
        ownCards.compactMap(\.location).map { MapPoint(latitude: $0.latitude, longitude: $0.longitude) }
    }

    private var ownCards: [Postcard] {
        store.cards.filter { $0.location != nil }.sorted { $0.created < $1.created }
    }

    /// Everyone else's postcards. The person's own uploads come back from the server too; they are drawn from
    /// this phone instead (ownPin, keyed by the card id the upload reuses), so they show even before the server returns them
    /// and never twice.
    private var othersVisible: [SharedPostcard] {
        let own = Set(store.cards.map(\.id.uuidString))
        return map.visible.filter { !own.contains($0.id) }
    }

    /// One pin covers about a seventh of the screen's height, in steps, so pins keep still while the map is dragged.
    private var cell: Double {
        pow(2, log2(max(region?.span.latitudeDelta ?? 0.05, 0.0005) / 7).rounded())
    }

    /// Whether a point is on screen now, or close to it: only those pins are drawn.
    private func isShown(_ point: MapPoint, margin: Double = 0.75) -> Bool {
        guard let region else { return true }
        let across = abs(point.longitude - region.center.longitude)
        return abs(point.latitude - region.center.latitude) <= region.span.latitudeDelta * margin
            && min(across, 360 - across) <= region.span.longitudeDelta * margin
    }

    /// The person's own cards on screen, those of one block together.
    private var ownStacks: [PinStacker.Cell<Postcard>] {
        let shown = ownCards.filter { card in card.location.map { isShown(MapPoint(latitude: $0.latitude, longitude: $0.longitude)) } ?? false }
        return PinStacker.cells(shown, cellDegrees: cell) { card in
            MapPoint(latitude: card.location?.latitude ?? 0, longitude: card.location?.longitude ?? 0)
        }
    }

    private var othersPins: [PinStacker.Pin] {
        PinStacker.stack(othersVisible.filter { isShown($0.point) }, cellDegrees: cell)
    }

    /// Where a pin hangs from its place: straight above it, or beside it when it would cover one of the `others`.
    private func anchor(_ point: MapPoint, own: Bool, others: [MapPoint]) -> UnitPoint {
        guard let region else { return .bottom }
        switch PinStacker.side(of: point, own: own, others: others,
                               latitudeSpan: region.span.latitudeDelta, longitudeSpan: region.span.longitudeDelta) {
        case .none: return .bottom
        case .left: return UnitPoint(x: 1.08, y: 1)
        case .right: return UnitPoint(x: -0.08, y: 1)
        }
    }

    private func ownPin(_ stack: PinStacker.Cell<Postcard>, others: [MapPoint] = []) -> some MapContent {
        Annotation(stack.items[0].place, coordinate: stack.point.coordinate, anchor: anchor(stack.point, own: true, others: others)) {
            Button {
                let ids = stack.items.count > 1 ? stack.items.map(\.id) : ownCards.map(\.id)
                viewer = HomeScreen.ViewerRequest(ids: ids, start: stack.items[0].id)
            } label: {
                StackPin(image: images.image(for: stack.items[0], store: store), count: stack.items.count,
                         audiences: Set(stack.items.map { map.isPublic($0) ? .everyone : .onlyMe }))
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("own-pin")
        }
        .annotationTitles(.hidden)
    }

    private var mapLayer: some View {
        let pins = tab == .world ? othersPins : []
        let mine = ownStacks
        return Map(position: $position) {
            if tab == .world {
                ForEach(pins) { pin in
                    Annotation(pin.postcards.first?.place ?? "", coordinate: pin.point.coordinate,
                               anchor: anchor(pin.point, own: false, others: mine.map(\.point))) {
                        Button {
                            popup = PopupRequest(postcards: pin.postcards, start: pin.postcards[0].id)
                        } label: {
                            StackPin(image: images.image(for: pin.postcards[0], size: .pin), count: pin.count)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityIdentifier("map-pin")
                    }
                    .annotationTitles(.hidden)
                }
                // The person's own postcards are on their world map too. Drawn from this phone, so a card
                // that was never put on the map is seen only here, never by anyone else.
                ForEach(mine) { stack in
                    ownPin(stack, others: pins.map(\.point))
                }
            } else {
                if ownCards.count > 1 {
                    MapPolyline(coordinates: ownCards.compactMap { $0.location?.coordinate })
                        .stroke(Quiet.dusk.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 6]))
                }
                ForEach(mine) { stack in
                    ownPin(stack)
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
            guard tab == .world else { return }
            if let movedAt {
                if let fitted, Self.close(context.region, to: fitted, zoom: 3) {
                    // The map fitted the region to the screen; what it settled on is what the person's moves are compared to.
                    self.fitted = context.region
                    self.movedAt = nil
                    return
                }
                // Still on the way there.
                if Date().timeIntervalSince(movedAt) < 2 { return }
                self.movedAt = nil
            }
            // Until the first postcards are in, the map has not been handed over to the person yet.
            guard loadedOnce else { return }
            guard map.manual || fitted == nil || !Self.close(context.region, to: fitted ?? context.region, zoom: 1.35) else { return }
            map.manual = true
            map.shownRegion = context.region
            wanderLoad(context.region)
        }
    }

    /// The first postcards of this visit: around the person, or where they left the map before the camera opened.
    private func open() async {
        location.start(for: .map, askIfNeeded: Self.asksForLocation)
        guard !loadedOnce else { return }
        if map.manual, let left = map.shownRegion {
            fitted = left
            movedAt = Date()
            position = .region(left)
            loadedOnce = true
            wanderLoad(left)
            return
        }
        // Most phones know where they are within a second: waiting for that avoids showing a far-away city first.
        if Self.asksForLocation {
            for _ in 0 ..< 30 where location.fix == nil && !location.denied {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
        }
        await reload()
        loadedOnce = true
    }

    private func reload() async {
        await map.load(around: userPoint, own: ownPoints)
        if !map.manual { fit() }
    }

    /// Postcards of the part the person moved to, once the map has rested there for a moment.
    private func wanderLoad(_ region: MKCoordinateRegion) {
        wander?.cancel()
        wander = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let middle = MapPoint(latitude: region.center.latitude, longitude: region.center.longitude)
            await map.loadMore(around: middle, radius: region.span.latitudeDelta * 111_320 * 0.6)
        }
    }

    /// Moves the map to the automatic range (世界) or around all own check-ins (我拍的).
    private func fit() {
        switch tab {
        case .world:
            if map.manual, let left = map.shownRegion {
                // Back from 我拍的: the part they were looking at.
                move(to: left)
                return
            }
            guard let center = map.center, let radius = map.radius else { return }
            let region = radius >= AutoRange.steps[AutoRange.steps.count - 1]
                ? MKCoordinateRegion(center: center.coordinate, span: MKCoordinateSpan(latitudeDelta: 120, longitudeDelta: 160))
                : MKCoordinateRegion(center: center.coordinate, latitudinalMeters: radius * 2.4, longitudinalMeters: radius * 2.4)
            move(to: region)
        case .mine:
            if let region = Self.region(around: ownPoints) { move(to: region) }
        }
    }

    private func move(to region: MKCoordinateRegion) {
        fitted = region
        movedAt = Date()
        withAnimation(.easeInOut(duration: 0.8)) { position = .region(region) }
    }

    /// Room for every point, never closer than a few streets.
    private static func region(around points: [MapPoint]) -> MKCoordinateRegion? {
        guard let first = points.first else { return nil }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for point in points {
            south = min(south, point.latitude)
            north = max(north, point.latitude)
            west = min(west, point.longitude)
            east = max(east, point.longitude)
        }
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
                                  span: MKCoordinateSpan(latitudeDelta: min(max((north - south) * 1.5, 0.02), 150),
                                                         longitudeDelta: min(max((east - west) * 1.4, 0.02), 340)))
    }

    /// The same place within a third of the span, and no more than `zoom` times closer or further.
    private static func close(_ shown: MKCoordinateRegion, to target: MKCoordinateRegion, zoom: Double) -> Bool {
        let latSpan = max(target.span.latitudeDelta, 0.0001)
        let shift = abs(shown.center.latitude - target.center.latitude) / latSpan
            + abs(shown.center.longitude - target.center.longitude) / max(target.span.longitudeDelta, 0.0001)
        let ratio = shown.span.latitudeDelta / latSpan
        return shift < 0.33 && ratio > 1 / zoom && ratio < zoom
    }

    // MARK: Top

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack {
                tabPicker
                Spacer()
                RoundIconButton(systemImage: "location", label: "回到我附近") {
                    wander?.cancel()
                    if location.denied, Self.asksForLocation { return model.report(LocationService.Problem.denied) }
                    Task {
                        location.start(for: .map, askIfNeeded: Self.asksForLocation)
                        await map.refit(around: userPoint, own: ownPoints)
                        fit()
                    }
                }
                .accessibilityIdentifier("locate")
            }
            // Once the person moves the map themselves there is nothing to explain, unless something went wrong.
            if tab == .mine || !map.manual || map.failed || !map.service.isLive {
                HStack {
                    rangeChip
                    Spacer()
                }
            }
            // Only once there is something of one's own to tell apart.
            if !ownCards.isEmpty {
                HStack {
                    pinKey
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
    }

    /// What the marks on the pins mean.
    private var pinKey: some View {
        HStack(spacing: 12) {
            AudienceLabel(isPublic: true)
            AudienceLabel(isPublic: false)
            if tab == .world {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(.white)
                        .frame(width: 13, height: 13)
                        .shadow(color: Quiet.ink.opacity(0.35), radius: 1.5, y: 0.5)
                    Text("别人的").font(Quiet.body(11.5)).foregroundStyle(Quiet.ink.opacity(0.8)).lineLimit(1)
                }
            }
        }
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 12)
        .frame(minHeight: 28)
        .background(Quiet.card.opacity(0.94), in: Capsule())
        .shadow(color: Quiet.ink.opacity(0.08), radius: 8, y: 3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pin-key")
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases) { item in
                Button {
                    withAnimation(Motion.settle) { tab = item }
                } label: {
                    Text(item.title)
                        .font(Quiet.body(14.5, weight: tab == item ? .semibold : .regular))
                        .lineLimit(1)
                        .foregroundStyle(tab == item ? .white : Quiet.ink)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 36)
                        .background { if tab == item { Capsule().fill(Quiet.dusk) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
                .accessibilityIdentifier("tab-" + item.rawValue)
            }
        }
        .padding(3)
        .background(Quiet.card, in: Capsule())
        .shadow(color: Quiet.ink.opacity(0.10), radius: 10, y: 4)
        .sensoryFeedback(.selection, trigger: tab)
    }

    /// Says what the map shows. When the postcards could not be loaded it says that, and a tap tries again.
    private var rangeChip: some View {
        Button {
            guard tab == .world, map.failed else { return }
            if map.manual, let region { wanderLoad(region) } else { Task { await reload() } }
        } label: { rangeLabel }
        .buttonStyle(PressableStyle(scale: 0.98))
        .allowsHitTesting(tab == .world && map.failed)
        .accessibilityIdentifier("range-chip")
    }

    private var rangeIcon: String {
        if tab == .mine { return "camera" }
        if map.failed, !map.loading { return "arrow.clockwise" }
        return "scope"
    }

    private var rangeLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: rangeIcon)
                .font(.system(size: 11, weight: .light))
                .foregroundStyle(Quiet.dusk)
            Group {
                if tab == .mine {
                    Text("我拍的 · \(ownCards.count)")
                } else if !loadedOnce || (map.loading && map.failed) {
                    Text("正在找附近的明信片")
                } else if map.failed {
                    Text("连不上街角地图 · 点这里重试")
                } else if map.elsewhere {
                    Text("附近还没有 · 带你看最近的街角")
                } else if othersVisible.isEmpty {
                    Text("附近还没有 · 来放第一张")
                } else if let radius = map.radius {
                    rangeText(radius)
                } else {
                    Text("街角地图")
                }
            }
            .font(Quiet.body(12))
            .lineLimit(1).minimumScaleFactor(0.7)
            if tab == .world, !map.service.isLive {
                Text("样例").font(Quiet.body(10.5, weight: .medium))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Quiet.mist, in: Capsule())
            }
        }
        .foregroundStyle(Quiet.ink.opacity(0.8))
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background(Quiet.card.opacity(0.94), in: Capsule())
        .shadow(color: Quiet.ink.opacity(0.08), radius: 8, y: 3)
    }

    private func rangeText(_ radius: Double) -> Text {
        switch AutoRange.label(for: radius) {
        case .metres(let metres): return Text("附近 \(metres) 米")
        case .kilometres(let km):
            return km <= 2 ? Text("附近 \(km) 公里") : Text("已自动扩大到 \(km) 公里")
        case .country: return Text("已自动扩大到全国")
        case .world: return Text("已自动扩大到全世界")
        }
    }

    // MARK: Bottom

    private var bottomArea: some View {
        VStack(spacing: 12) {
            let nearby = tab == .world ? nearby : []
            if !nearby.isEmpty { nearbyStrip(nearby) }
            bottomBar
        }
    }

    /// 附近: what is on screen once the person has moved the map themselves, else everything within the automatic
    /// range; the closest first.
    private var nearby: [SharedPostcard] {
        let all = othersVisible
        if map.manual, let region {
            let middle = MapPoint(latitude: region.center.latitude, longitude: region.center.longitude)
            return all.filter { isShown($0.point, margin: 0.5) }.sorted { middle.distance(to: $0.point) < middle.distance(to: $1.point) }
        }
        guard let center = map.center else { return all }
        let reach = map.radius ?? AutoRange.world
        return all.map { ($0, center.distance(to: $0.point)) }.filter { $0.1 <= reach }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func nearbyStrip(_ nearby: [SharedPostcard]) -> some View {
        let shown = Array(nearby.prefix(12))
        return VStack(alignment: .leading, spacing: 8) {
            // On a plate of its own, as the labels at the top: street names under it made it hard to read.
            (Text("附近") + Text(verbatim: " · \(nearby.count)"))
                .font(Quiet.body(12, weight: .medium)).foregroundStyle(Quiet.ink.opacity(0.8)).lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(Quiet.card.opacity(0.92), in: Capsule())
                .padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(shown) { postcard in
                        Button {
                            popup = PopupRequest(postcards: shown, start: postcard.id)
                        } label: {
                            NearbyCard(postcard: postcard, distance: userPoint.map { $0.distance(to: postcard.point) })
                        }
                        .buttonStyle(PressableStyle(scale: 0.97))
                        .accessibilityIdentifier("nearby-card")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            }
            // As tall as its cards: left alone, a horizontal scroll view takes all the height it is offered and
            // covers the map.
            .frame(height: 82)
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center) {
            Button { showingAlbum = true } label: {
                VStack(spacing: 5) {
                    PostcardPileGlyph(image: store.latest.flatMap { images.image(for: $0, store: store) }, width: 31)
                        .frame(height: 40)
                    Text("打卡册").font(Quiet.body(11)).foregroundStyle(Quiet.ink.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(minWidth: 64, minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("album-open")
            Spacer()
            HomeShutter { model.openCamera() }
            Spacer()
            barButton("我的", systemImage: "person.crop.circle", identifier: "mine") { showingMine = true }
        }
        .padding(.horizontal, 34)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                .fill(Quiet.card)
                .shadow(color: Quiet.ink.opacity(0.08), radius: 16, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func barButton(_ title: LocalizedStringKey, systemImage: String, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                QuietGlyph(systemImage: systemImage, size: 17, plate: 40)
                Text(title).font(Quiet.body(11)).foregroundStyle(Quiet.ink.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(minWidth: 64, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier(identifier)
    }
}

extension MapPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// A map pin: the newest postcard's picture on a white stamp, a count when several share the block.
struct StackPin: View {
    let image: UIImage?
    let count: Int
    /// Set on the person's own postcards: a dusk-blue frame tells them from everyone else's, and a globe or a lock
    /// says who can see them. A stack can hold both.
    var audiences: Set<Audience> = []
    enum Audience: CaseIterable { case everyone, onlyMe }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                if count > 1 {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                        .frame(width: 50, height: 50)
                        .rotationEffect(.degrees(8))
                        .shadow(color: Quiet.ink.opacity(0.15), radius: 4, y: 2)
                }
                PinThumbnail(image: image)
                    .overlay {
                        if !audiences.isEmpty {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Quiet.dusk, lineWidth: 2.5)
                        }
                    }
            }
            if count > 1 {
                Text(verbatim: "\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20)
                    .background(Quiet.postmark, in: Capsule())
                    .offset(x: 8, y: -8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: -4) {
                ForEach(Audience.allCases.filter(audiences.contains), id: \.self) { AudienceMark(isPublic: $0 == .everyone, size: 20) }
            }
            .offset(x: -7, y: 6)
        }
        .padding(.bottom, 4)
    }
}

/// Who can see one of the person's own postcards: a white globe on dusk blue when it is public, a lock on white when
/// it is only on this phone.
struct AudienceMark: View {
    let isPublic: Bool
    var size: CGFloat = 16

    var body: some View {
        Image(systemName: isPublic ? "globe" : "lock.fill")
            .font(.system(size: size * (isPublic ? 0.62 : 0.5), weight: .medium))
            .foregroundStyle(isPublic ? .white : Quiet.dusk)
            .frame(width: size, height: size)
            .background(isPublic ? Quiet.dusk : .white, in: Circle())
            .overlay(Circle().strokeBorder(isPublic ? .white : Quiet.dusk, lineWidth: 1.2))
            .accessibilityHidden(true)
    }
}

struct AudienceLabel: View {
    let isPublic: Bool

    var body: some View {
        HStack(spacing: 5) {
            AudienceMark(isPublic: isPublic)
            Text(isPublic ? LocalizedStringKey("已公开") : LocalizedStringKey("仅自己可见"))
                .font(Quiet.body(11.5)).foregroundStyle(Quiet.ink.opacity(0.8)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One card in the 附近 strip: picture, place and distance.
private struct NearbyCard: View {
    let postcard: SharedPostcard
    let distance: Double?
    @EnvironmentObject private var images: MapImages

    var body: some View {
        HStack(spacing: 10) {
            PinThumbnail(image: images.image(for: postcard, size: .pin))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: postcard.place.isEmpty ? String(localized: "街角") : postcard.place)
                    .font(Typeface.kai(14.5))
                    .foregroundStyle(Quiet.ink)
                    .lineLimit(1).minimumScaleFactor(0.75)
                HStack(spacing: 6) {
                    Text(verbatim: postcard.nickname).lineLimit(1)
                    if let distance {
                        Text(verbatim: "·")
                        Text(verbatim: DistanceText.short(distance)).monospacedDigit()
                    }
                }
                .font(Quiet.body(11))
                .foregroundStyle(Quiet.secondary)
            }
            .frame(width: 104, alignment: .leading)
        }
        .frame(height: 50)
        .padding(8)
        .quietCard(radius: 16)
    }
}

enum DistanceText {
    static func short(_ metres: Double) -> String {
        let measurement = metres < 1_000
            ? Measurement(value: (metres / 10).rounded() * 10, unit: UnitLength.meters)
            : Measurement(value: metres / 1_000, unit: UnitLength.kilometers)
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                  numberFormatStyle: .number.precision(.fractionLength(0 ... (metres < 10_000 ? 1 : 0)))))
    }
}

/// The 打卡册 over the map, with its own undo bar since the root's sits under this cover.
struct AlbumCover: View {
    let close: () -> Void
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HomeScreen(close: close)
            .background(Quiet.mist.ignoresSafeArea())
            .overlay(alignment: .bottom) {
                if let pending = model.pendingUndo {
                    UndoBar(count: pending.removed.cards.count) { model.undoRemove() }
                        .padding(.bottom, 128)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.settle, value: model.pendingUndo)
            .environment(\.colorScheme, .light)
    }
}

/// The undo bar for cards just deleted.
struct UndoOverlay: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let pending = model.pendingUndo {
                    UndoBar(count: pending.removed.cards.count) { model.undoRemove() }
                        .padding(.bottom, 128)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.settle, value: model.pendingUndo)
    }
}
