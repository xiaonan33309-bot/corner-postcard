import Foundation
import MapKit
import SwiftUI
import UIKit

/// The 街角地图's state: what the world map shows, how far it reaches, and what this person has put up, kept,
/// reported or blocked. Kept, reported and blocked stay on the phone.
@MainActor
final class SharedMapModel: ObservableObject {
    /// Everything loaded around the map's middle, before blocks and reports are taken out.
    @Published private(set) var loaded: [SharedPostcard] = []
    @Published private(set) var center: MapPoint?
    /// The automatic reach, in metres. Nil until the first load.
    @Published private(set) var radius: Double?
    /// The person moved or zoomed the map themselves: the range stops following the postcards until they tap locate.
    @Published var manual = false
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var published: [PublishedEntry] = []
    @Published private(set) var kept: [SharedPostcard] = []
    @Published private(set) var blocked: [BlockedTraveller] = []
    @Published private(set) var reported: Set<String> = []

    struct PublishedEntry: Codable, Identifiable, Equatable {
        var id: String { shared.id }
        var shared: SharedPostcard
        var cardID: UUID
        /// Nil for postcards found again on the server after a reinstall.
        var precision: SharePrecision?
        /// What the card said when it was put up, to tell when the map still shows an older version.
        var stamp: String?
    }

    /// Nobody has a postcard within reach, so the map went to the closest corner that has one.
    @Published private(set) var elsewhere = false
    /// The part of the map last on screen, so coming back from the camera finds the map where it was left.
    var shownRegion: MKCoordinateRegion?
    /// Someone tapped 导航 on this postcard; the map draws the way there.
    @Published var navigateTo: SharedPostcard?
    /// How the map's camera distance and the part on screen go together on this phone.
    var ground = GroundView()
    /// Reports that have not reached the server yet; sent again the next time the map loads.
    private var unsent: [String: ReportRules.Reason] = [:]
    /// The newest load wins: an older answer that arrives late is dropped.
    private var loadID = 0

    struct BlockedTraveller: Codable, Identifiable, Equatable {
        var id: String { code }
        var code: String
        var nickname: String
    }

    let service: SharedMapService
    private let defaults: UserDefaults

    init(service: SharedMapService, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
        published = Self.read([PublishedEntry].self, defaults, "map.published") ?? []
        kept = Self.read([SharedPostcard].self, defaults, "map.kept") ?? []
        blocked = Self.read([BlockedTraveller].self, defaults, "map.blocked") ?? []
        reported = Set(Self.read([String].self, defaults, "map.reported") ?? [])
        unsent = Self.read([String: ReportRules.Reason].self, defaults, "map.unsentReports") ?? [:]
    }

    /// What the map shows: loaded postcards minus blocked travellers and ones this person reported.
    var visible: [SharedPostcard] {
        shown(loaded)
    }

    /// Loads the widest useful circle once, then picks the reach from it: the closest step with eight postcards.
    /// `own` holds the person's own check-ins, which their world map also shows, so the range counts them.
    /// With nobody in the whole country, the world is asked, and the map opens on the closest postcard there is;
    /// `staying` keeps it on the person instead (the locate button).
    func load(around point: MapPoint?, own: [MapPoint] = [], staying: Bool = false) async {
        loadID += 1
        let id = loadID
        loading = true
        defer { if id == loadID { loading = false } }
        await sendReports()
        do {
            var found: [SharedPostcard]
            if let point {
                found = try await service.postcards(near: point, radius: AutoRange.country)
                if shown(found).isEmpty { found = try await service.postcards(near: point, radius: AutoRange.world) }
            } else {
                found = try await service.postcards(near: MapPoint(latitude: 31.23, longitude: 121.47), radius: AutoRange.world)
            }
            guard id == loadID else { return }
            failed = false
            loaded = found
            let points = visible.map(\.point)
            elsewhere = false
            if let point {
                let reachable = (points + own).contains { point.distance(to: $0) <= AutoRange.country }
                if !reachable, !staying, let closest = AutoRange.nearest(to: point, in: points) {
                    center = closest
                    elsewhere = true
                } else {
                    center = point
                }
            } else {
                // No location: start from the place with the most postcards, never a guess from the network.
                center = AutoRange.busiest(points) ?? AutoRange.busiest(own) ?? MapPoint(latitude: 31.23, longitude: 121.47)
            }
            guard !manual, let center else { return }
            let near = (points + own).filter { center.distance(to: $0) <= AutoRange.country }
            // Nothing around the person at all: their own neighbourhood, not a map of the whole earth.
            radius = near.isEmpty ? 5_000 : AutoRange.radius(around: center, postcards: near)
        } catch {
            guard id == loadID else { return }
            failed = true
            if !manual, let middle = point ?? center ?? AutoRange.busiest(own) {
                center = middle
                radius = own.isEmpty ? 5_000 : AutoRange.radius(around: middle, postcards: own)
            }
        }
    }

    /// Postcards of a part of the map the person moved to themselves, added to the ones already there.
    func loadMore(around point: MapPoint, radius reach: Double) async {
        let id = loadID
        loading = true
        defer { if id == loadID { loading = false } }
        do {
            let found = try await service.postcards(near: point, radius: min(max(reach, 2_000), AutoRange.world))
            guard id == loadID, !Task.isCancelled else { return }
            failed = false
            let fresh = Set(found.map(\.id))
            // The newest part stays; a long wander around the world does not pile up for ever.
            loaded = Array((found + loaded.filter { !fresh.contains($0.id) }).prefix(1_000))
        } catch {
            guard id == loadID, !Task.isCancelled else { return }
            failed = true
        }
    }

    /// The locate button: back to automatic range around the person.
    func refit(around point: MapPoint?, own: [MapPoint] = []) async {
        manual = false
        await load(around: point, own: own, staying: true)
    }

    private func shown(_ postcards: [SharedPostcard]) -> [SharedPostcard] {
        let blockedCodes = Set(blocked.map(\.code))
        return postcards.filter { !blockedCodes.contains($0.code) && !reported.contains($0.id) }
    }

    // MARK: Publishing

    func publish(_ upload: SharedUpload, precision: SharePrecision, stamp: String? = nil,
                 progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let text = upload.place + "\n" + upload.traveller.nickname
        if ContentFilter.isBlocked(text) { throw SharedMapError.blockedWords }
        let shared = try await service.publish(upload, progress: progress)
        published.removeAll { $0.cardID == upload.localID }
        published.insert(PublishedEntry(shared: shared, cardID: upload.localID, precision: precision, stamp: stamp), at: 0)
        save(published, "map.published")
        loaded.removeAll { $0.id == shared.id }
        loaded.append(shared)
    }

    func entry(for card: Postcard) -> PublishedEntry? { published.first { $0.cardID == card.id } }

    func isPublished(_ card: Postcard) -> Bool { entry(for: card) != nil }

    /// The card was changed after it was put up, so the map shows an older version.
    func isOutdated(_ card: Postcard) -> Bool {
        guard let stamp = entry(for: card)?.stamp else { return false }
        return card.differs(fromMapStamp: stamp)
    }

    /// Other people see it now: put up, and not taken down after reports.
    func isPublic(_ card: Postcard) -> Bool { entry(for: card).map { $0.shared.removed != true } ?? false }

    /// What the card's map button says.
    func buttonTitle(for card: Postcard) -> LocalizedStringKey {
        guard isPublished(card) else { return "分享到地图" }
        return isOutdated(card) ? "更新地图" : "在地图上"
    }

    func withdraw(_ entry: PublishedEntry) async throws {
        try await service.withdraw(entry.shared.id)
        published.removeAll { $0.id == entry.id }
        loaded.removeAll { $0.id == entry.shared.id }
        save(published, "map.published")
    }

    /// Takes everything down, going on past one that fails; the last problem is thrown at the end.
    func withdrawAll(_ entries: [PublishedEntry]? = nil) async throws {
        var problem: Error?
        for entry in entries ?? published {
            do { try await withdraw(entry) } catch { problem = error }
        }
        if let problem { throw problem }
    }

    /// Deletes the traveller: every postcard they put up, the claim on their number, and what this phone remembers of
    /// the map. Stops at the first thing that could not be deleted, so it can be tried again.
    func forget(_ traveller: Traveller) async throws {
        // Those put up from another phone too.
        for postcard in try await service.mine() where !published.contains(where: { $0.shared.id == postcard.id }) {
            try await service.withdraw(postcard.id)
        }
        try await withdrawAll()
        try await service.unregister(traveller)
        published = []
        save(published, "map.published")
    }

    /// Finds this person's postcards on the server again: after a reinstall or on a new phone the list here is empty,
    /// but the postcards are still up and must stay withdrawable. Also learns which ones were taken down.
    func recoverPublished() async {
        guard let mine = try? await service.mine() else { return }
        var changed = false
        for postcard in mine {
            if let index = published.firstIndex(where: { $0.shared.id == postcard.id }) {
                if published[index].shared.removed != postcard.removed {
                    published[index].shared.removed = postcard.removed
                    changed = true
                }
            } else if let card = UUID(uuidString: postcard.id) {
                published.append(PublishedEntry(shared: postcard, cardID: card, precision: nil, stamp: nil))
                changed = true
            }
        }
        guard changed else { return }
        published.sort { $0.shared.taken > $1.shared.taken }
        save(published, "map.published")
    }

    /// The new nickname also goes on the postcards already up. Quietly tries again at the next launch if offline.
    func rename(to nickname: String) async {
        let old = published.filter { $0.shared.nickname != nickname }.map(\.shared.id)
        guard !old.isEmpty, (try? await service.rename(old, to: nickname)) != nil else { return }
        for index in published.indices { published[index].shared.nickname = nickname }
        for index in loaded.indices where old.contains(loaded[index].id) { loaded[index].nickname = nickname }
        save(published, "map.published")
    }

    // MARK: Keeping, reporting, blocking

    func isKept(_ postcard: SharedPostcard) -> Bool { kept.contains { $0.id == postcard.id } }

    func toggleKeep(_ postcard: SharedPostcard) {
        if isKept(postcard) {
            kept.removeAll { $0.id == postcard.id }
            SharedPictures.remove(postcard.id, in: .kept)
        } else {
            // A copy of its own: the server's cached file can be cleared at any time.
            SharedPictures.keep(postcard, in: .kept)
            kept.insert(postcard, at: 0)
        }
        save(kept, "map.kept")
    }

    /// Hides the postcard for this person at once, then tells the server. False when the report could not be sent
    /// yet (no network, or not signed in to iCloud); it is kept and sent later.
    @discardableResult
    func report(_ postcard: SharedPostcard, reason: ReportRules.Reason) async -> Bool {
        reported.insert(postcard.id)
        save(Array(reported), "map.reported")
        if isKept(postcard) { toggleKeep(postcard) }
        unsent[postcard.id] = reason
        save(unsent, "map.unsentReports")
        await sendReports()
        return unsent[postcard.id] == nil
    }

    private func sendReports() async {
        for (id, reason) in unsent {
            guard (try? await service.report(id, reason: reason)) != nil else { return }
            unsent[id] = nil
            save(unsent, "map.unsentReports")
        }
    }

    func block(_ postcard: SharedPostcard) {
        guard !blocked.contains(where: { $0.code == postcard.code }) else { return }
        blocked.append(BlockedTraveller(code: postcard.code, nickname: postcard.nickname))
        save(blocked, "map.blocked")
    }

    func unblock(_ traveller: BlockedTraveller) {
        blocked.removeAll { $0.code == traveller.code }
        save(blocked, "map.blocked")
    }

    // MARK: Storage

    private func save<Value: Encodable>(_ value: Value, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ defaults: UserDefaults, _ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
