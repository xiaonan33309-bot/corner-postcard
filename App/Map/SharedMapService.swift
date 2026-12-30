import CloudKit
import CoreLocation
import Foundation
import UIKit

/// What goes up when someone puts a postcard on the 街角地图: the finished postcard image and coarse facts.
struct SharedUpload {
    var localID: UUID
    var image: UIImage
    var layout: PostcardLayout
    var place: String
    /// Already coarsened.
    var point: MapPoint
    var taken: Date
    var traveller: Traveller
}

enum SharedMapError: LocalizedError {
    case notSignedIn
    case blockedWords
    case blockedPicture
    case removed
    case banned
    case unavailable

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return String(localized: "要先在系统设置里登录 iCloud，才能放到街角地图。")
        case .blockedWords: return String(localized: "这张明信片里有不适合公开的文字，改一下再放上去吧。")
        case .blockedPicture: return String(localized: "这张画面可能不适合公开，不能放到街角地图。")
        case .removed: return String(localized: "这张明信片因为被举报已经撤下，不能再放上去。")
        case .banned: return String(localized: "这张旅人证因为违反街角公约，不能再往地图上放明信片。")
        case .unavailable: return String(localized: "街角地图暂时连不上，稍后再试。")
        }
    }
}

extension SharedMapError {
    /// A CloudKit or network error in the app's own words; its own errors as they are.
    static func text(for error: Error) -> String {
        if let own = error as? SharedMapError { return own.localizedDescription }
        if (error as? CKError)?.code == .notAuthenticated { return SharedMapError.notSignedIn.localizedDescription }
        return SharedMapError.unavailable.localizedDescription
    }
}

/// The shared map's server. `CloudKitMapService` is the real one (CloudKit public database); `PreviewMapService`
/// runs before the iCloud container is switched on: it shows the sample postcards around the person and keeps
/// their own uploads on the phone only.
protocol SharedMapService: AnyObject {
    /// True when uploads really reach other people.
    var isLive: Bool { get }
    func postcards(near center: MapPoint, radius: Double) async throws -> [SharedPostcard]
    /// One postcard again, when its picture is no longer on the phone. Nil when it has been withdrawn.
    func postcard(_ id: String) async throws -> SharedPostcard?
    /// Everything this person has put up, so a reinstalled app can still withdraw it.
    func mine() async throws -> [SharedPostcard]
    /// Puts a postcard up, or replaces the one put up from the same card. `progress` gets how much has been sent, 0 to 1.
    func publish(_ upload: SharedUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> SharedPostcard
    func withdraw(_ id: String) async throws
    func report(_ id: String, reason: ReportRules.Reason) async throws
    /// Puts a new nickname on the postcards already up.
    func rename(_ ids: [String], to nickname: String) async throws
    /// Whether another traveller already holds this number.
    func isTaken(code: String) async -> Bool
    /// Claims the number for this person, so nobody else draws it. False when it could not be sent.
    func register(_ traveller: Traveller) async -> Bool
    /// Gives the number back, when the person deletes their card.
    func unregister(_ traveller: Traveller) async throws
}

enum SharedMap {
    /// The CloudKit container named in Info.plist (SharedMapContainer). Absent until the app's iCloud capability is
    /// switched on, so the app never touches CloudKit without its entitlement.
    @MainActor static func makeService() -> SharedMapService {
        if let identifier = Bundle.main.object(forInfoDictionaryKey: "SharedMapContainer") as? String, !identifier.isEmpty,
           !ProcessInfo.processInfo.arguments.contains("-corner-postcard-ui-tests"),
           // Unit tests run inside the app without a signed iCloud entitlement.
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            return CloudKitMapService(container: CKContainer(identifier: identifier))
        }
        return PreviewMapService()
    }
}

// MARK: CloudKit

/// Record types in the public database:
/// - Postcard: nickname, code, place, location (CLLocation), taken, layout, aspect, image (asset), hidden (0/1)
/// - Report: postcard (record name), reason. Anyone may create; only the developer reads them all.
/// - Traveller: record name "traveller-<code>", issued. Claims a number.
final class CloudKitMapService: SharedMapService {
    private let database: CKDatabase
    private let container: CKContainer

    init(container: CKContainer) {
        self.container = container
        database = container.publicCloudDatabase
    }

    var isLive: Bool { true }

    func postcards(near center: MapPoint, radius: Double) async throws -> [SharedPostcard] {
        // The question is asked about a point rounded to about 1 km, so it never says where the person stands.
        let location = CLLocation(latitude: (center.latitude * 100).rounded() / 100,
                                  longitude: (center.longitude * 100).rounded() / 100)
        // CloudKit measures this distance in kilometres. The whole world needs no distance at all.
        let predicate = radius >= AutoRange.world ? NSPredicate(format: "hidden == 0")
            : NSPredicate(format: "distanceToLocation:fromLocation:(location, %@) < %f AND hidden == 0",
                          location, radius / 1_000 + 1)
        let query = CKQuery(recordType: "Postcard", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "taken", ascending: false)]
        let (results, _) = try await database.records(matching: query, resultsLimit: 200)
        let records = results.compactMap { try? $0.1.get() }
        let hidden = try await reportedEnough(records.map(\.recordID.recordName))
        let banned = await Moderation.shared.bannedCodes()
        return records.compactMap(Self.postcard).filter { !hidden.contains($0.id) && !banned.contains($0.code) }
    }

    func postcard(_ id: String) async throws -> SharedPostcard? {
        do {
            return Self.postcard(try await database.record(for: CKRecord.ID(recordName: id)))
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    func mine() async throws -> [SharedPostcard] {
        guard try await container.accountStatus() == .available else { return [] }
        let me = CKRecord.Reference(recordID: try await container.userRecordID(), action: .none)
        let query = CKQuery(recordType: "Postcard", predicate: NSPredicate(format: "creatorUserRecordID == %@", me))
        var (results, cursor) = try await database.records(matching: query, resultsLimit: 200)
        while let next = cursor {
            let page = try await database.records(continuingMatchFrom: next, resultsLimit: 200)
            results += page.matchResults
            cursor = page.queryCursor
        }
        return results.compactMap { try? $0.1.get() }.compactMap { record in
            guard var postcard = Self.postcard(record) else { return nil }
            // CloudKit may clear its own copy of the picture at any time.
            if let kept = SharedPictures.keep(postcard, in: .own) { postcard.imageURL = kept }
            return postcard
        }
    }

    /// Postcards with three or more reports, which every phone hides until they have been looked at.
    private func reportedEnough(_ ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let query = CKQuery(recordType: "Report", predicate: NSPredicate(format: "postcard IN %@", ids))
        let (results, _) = try await database.records(matching: query, desiredKeys: ["postcard"], resultsLimit: 400)
        var counts: [String: Int] = [:]
        for record in results.compactMap({ try? $0.1.get() }) {
            if let id = record["postcard"] as? String { counts[id, default: 0] += 1 }
        }
        return Set(counts.filter { ReportRules.isHidden(reports: $0.value) }.keys)
    }

    func publish(_ upload: SharedUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> SharedPostcard {
        guard try await container.accountStatus() == .available else { throw SharedMapError.notSignedIn }
        if await Moderation.shared.bannedCodes().contains(upload.traveller.code) { throw SharedMapError.banned }
        // Kept on the phone (not in tmp): 我的 shows this picture for as long as the postcard is on the map.
        let id = CKRecord.ID(recordName: upload.localID.uuidString)
        guard let data = upload.image.jpegData(compressionQuality: 0.82) else { throw SharedMapError.unavailable }
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try data.write(to: staged)
        defer { try? FileManager.default.removeItem(at: staged) }
        // The same card again replaces what is up, unless the developer took it down.
        let record = try await existing(id) ?? CKRecord(recordType: "Postcard", recordID: id)
        if (record["hidden"] as? NSNumber)?.intValue == 1 { throw SharedMapError.removed }
        record["hidden"] = NSNumber(value: 0)
        record["nickname"] = upload.traveller.nickname
        record["code"] = upload.traveller.code
        record["place"] = upload.place
        record["location"] = CLLocation(latitude: upload.point.latitude, longitude: upload.point.longitude)
        record["taken"] = upload.taken
        record["layout"] = upload.layout.rawValue
        record["aspect"] = NSNumber(value: Double(upload.image.size.width / max(upload.image.size.height, 1)))
        record["image"] = CKAsset(fileURL: staged)
        guard var postcard = Self.postcard(try await save(record, progress: progress)) else { throw SharedMapError.unavailable }
        postcard.imageURL = SharedPictures.write(data, for: postcard.id, in: .own)
        return postcard
    }

    /// Saves one record, telling how much of it has been sent. Gives up after a while instead of waiting for days, as
    /// CloudKit would.
    private func save(_ record: CKRecord, progress: @escaping @Sendable (Double) -> Void) async throws -> CKRecord {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 180
        let operation = CKModifyRecordsOperation(recordsToSave: [record])
        operation.configuration = configuration
        operation.savePolicy = .ifServerRecordUnchanged
        operation.perRecordProgressBlock = { _, part in progress(part) }
        let saved = SaveResult()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.perRecordSaveBlock = { _, result in saved.value = result }
                operation.modifyRecordsResultBlock = { result in
                    if let record = saved.value { return continuation.resume(with: record) }
                    if case .failure(let error) = result { return continuation.resume(throwing: error) }
                    continuation.resume(throwing: SharedMapError.unavailable)
                }
                database.add(operation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    /// Written and read by one operation's callbacks, which come one after another.
    private final class SaveResult: @unchecked Sendable {
        var value: Result<CKRecord, Error>?
    }

    private func existing(_ id: CKRecord.ID) async throws -> CKRecord? {
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    func withdraw(_ id: String) async throws {
        do {
            _ = try await database.deleteRecord(withID: CKRecord.ID(recordName: id))
        } catch let error as CKError where error.code == .unknownItem {
            // Already gone from the map.
        }
        SharedPictures.remove(id, in: .own)
    }

    func rename(_ ids: [String], to nickname: String) async throws {
        for id in ids {
            do {
                let record = try await database.record(for: CKRecord.ID(recordName: id))
                guard record["nickname"] as? String != nickname else { continue }
                record["nickname"] = nickname
                _ = try await database.save(record)
            } catch let error as CKError where error.code == .unknownItem {
                continue
            }
        }
    }

    func report(_ id: String, reason: ReportRules.Reason) async throws {
        guard try await container.accountStatus() == .available else { throw SharedMapError.notSignedIn }
        let record = CKRecord(recordType: "Report")
        record["postcard"] = id
        record["reason"] = reason.rawValue
        _ = try await database.save(record)
    }

    func isTaken(code: String) async -> Bool {
        (try? await database.record(for: CKRecord.ID(recordName: "traveller-" + code))) != nil
    }

    func register(_ traveller: Traveller) async -> Bool {
        let id = CKRecord.ID(recordName: "traveller-" + traveller.code)
        let record = CKRecord(recordType: "Traveller", recordID: id)
        record["issued"] = traveller.issued
        do {
            _ = try await database.save(record)
            return true
        } catch let error as CKError where error.code == .serverRecordChanged {
            return true // Claimed on an earlier try.
        } catch {
            return false
        }
    }

    func unregister(_ traveller: Traveller) async throws {
        do {
            _ = try await database.deleteRecord(withID: CKRecord.ID(recordName: "traveller-" + traveller.code))
        } catch let error as CKError where error.code == .unknownItem {
            // Never claimed.
        }
    }

    private static func postcard(_ record: CKRecord) -> SharedPostcard? {
        guard let location = record["location"] as? CLLocation else { return nil }
        return SharedPostcard(id: record.recordID.recordName,
                              nickname: record["nickname"] as? String ?? "",
                              code: record["code"] as? String ?? "",
                              place: record["place"] as? String ?? "",
                              point: MapPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
                              taken: record["taken"] as? Date ?? record.creationDate ?? Date(),
                              layout: record["layout"] as? String ?? PostcardLayout.scenic.rawValue,
                              aspect: (record["aspect"] as? NSNumber)?.doubleValue ?? 1.5,
                              imageURL: (record["image"] as? CKAsset)?.fileURL,
                              sampleName: nil,
                              removed: (record["hidden"] as? NSNumber)?.intValue == 1 ? true : nil)
    }
}

/// Travellers the developer has removed from the map for breaking the 街角公约: a short public list of numbers on the
/// support site (moderation.json), read at most once an hour. Without the network the last list still counts.
actor Moderation {
    static let shared = Moderation()
    private static let url = URL(string: "https://xiaonan33309-bot.github.io/streetroam-support/moderation.json")!
    private static let key = "map.banned"
    private var checked: Date?

    private struct List: Decodable { var banned: [String] }

    func bannedCodes() async -> Set<String> {
        if checked.map({ Date().timeIntervalSince($0) > 3_600 }) ?? true {
            checked = Date()
            var request = URLRequest(url: Self.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let list = try? JSONDecoder().decode(List.self, from: data) {
                UserDefaults.standard.set(list.banned, forKey: Self.key)
            }
        }
        return Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }
}

/// Pictures of shared postcards that must outlive CloudKit's cache: the person's own ones and the ones they kept.
/// Found by the postcard's id, never by a stored path, because the app's folder moves with every update.
enum SharedPictures {
    enum Shelf: String { case own = "SharedPublished", kept = "SharedKept" }

    static func file(_ id: String, in shelf: Shelf) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent(shelf.rawValue, isDirectory: true).appendingPathComponent(id + ".jpg")
    }

    @discardableResult
    static func write(_ data: Data, for id: String, in shelf: Shelf) -> URL? {
        let target = file(id, in: shelf)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: target, options: .atomic)) == nil ? nil : target
    }

    /// Copies the picture a postcard came with to a shelf.
    @discardableResult
    static func keep(_ postcard: SharedPostcard, in shelf: Shelf) -> URL? {
        guard let url = postcard.imageURL, let data = try? Data(contentsOf: url) else { return nil }
        return write(data, for: postcard.id, in: shelf)
    }

    static func remove(_ id: String, in shelf: Shelf) {
        try? FileManager.default.removeItem(at: file(id, in: shelf))
    }

    /// Where the picture is now: on a shelf, or where the server left it.
    static func current(_ postcard: SharedPostcard) -> URL? {
        for shelf in [Shelf.own, .kept] {
            let url = file(postcard.id, in: shelf)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        guard let url = postcard.imageURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

// MARK: Preview

/// Before the iCloud container is on: the six sample postcards scattered around wherever the map looks, marked as
/// samples, plus the person's own uploads kept in a file on the phone.
final class PreviewMapService: SharedMapService {
    private let file: URL
    private var own: [SharedPostcard]

    init(directory: URL? = nil) {
        let folder = directory ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("shared-map-preview.json")
        own = (try? JSONDecoder().decode([SharedPostcard].self, from: Data(contentsOf: file))) ?? []
        #if DEBUG
        // Many postcards already on the map, four days apart: -map-test-published 120
        let samples = Self.samples(around: MapPoint(latitude: 31.23, longitude: 121.47))
        for index in 0 ..< UserDefaults.standard.integer(forKey: "map-test-published") {
            var postcard = samples[index % samples.count]
            postcard.id = UUID().uuidString
            postcard.taken = Date(timeIntervalSinceNow: Double(-index) * 4 * 86_400)
            own.append(postcard)
        }
        #endif
    }

    var isLive: Bool { false }

    func postcards(near center: MapPoint, radius: Double) async throws -> [SharedPostcard] {
        if ProcessInfo.processInfo.arguments.contains("-map-offline") { throw SharedMapError.unavailable }
        return Self.samples(around: center) + own.filter { center.distance(to: $0.point) <= radius }
    }

    func postcard(_ id: String) async throws -> SharedPostcard? { own.first { $0.id == id } }

    func mine() async throws -> [SharedPostcard] { own }

    func rename(_ ids: [String], to nickname: String) async throws {
        for index in own.indices where ids.contains(own[index].id) { own[index].nickname = nickname }
        save()
    }

    func publish(_ upload: SharedUpload, progress: @escaping @Sendable (Double) -> Void) async throws -> SharedPostcard {
        // About as long as a real upload of a postcard, so its animation can be seen and tested, and long enough
        // that a UI test on a slow simulator can still press 取消 before it is done (at 2.75 s it sometimes could not).
        for step in 0 ... 24 {
            progress(Double(step) / 24)
            try await Task.sleep(for: .milliseconds(250))
        }
        let folder = file.deletingLastPathComponent().appendingPathComponent("SharedPreview", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(upload.localID.uuidString + ".jpg")
        try upload.image.jpegData(compressionQuality: 0.85)?.write(to: url)
        let postcard = SharedPostcard(id: upload.localID.uuidString, nickname: upload.traveller.nickname,
                                      code: upload.traveller.code, place: upload.place, point: upload.point,
                                      taken: upload.taken, layout: upload.layout.rawValue,
                                      aspect: Double(upload.image.size.width / max(upload.image.size.height, 1)),
                                      imageURL: url, sampleName: nil)
        own.removeAll { $0.id == postcard.id }
        own.append(postcard)
        save()
        return postcard
    }

    func withdraw(_ id: String) async throws {
        if let url = own.first(where: { $0.id == id })?.imageURL { try? FileManager.default.removeItem(at: url) }
        own.removeAll { $0.id == id }
        save()
    }

    func report(_ id: String, reason: ReportRules.Reason) async throws {}

    func isTaken(code: String) async -> Bool { false }

    func register(_ traveller: Traveller) async -> Bool { true }

    func unregister(_ traveller: Traveller) async throws {}

    private func save() {
        if let data = try? JSONEncoder().encode(own) { try? data.write(to: file, options: .atomic) }
    }

    /// The samples, a few hundred metres to a few kilometres around `center`, always in the same places for it.
    static func samples(around center: MapPoint) -> [SharedPostcard] {
        let offsets: [(Double, Double)] = [(0.004, 0.003), (-0.006, 0.007), (0.011, -0.009), (-0.015, -0.004),
                                           (0.021, 0.018), (-0.03, 0.026)]
        let names = ["晚风", "Wren", "半夏", "Sora", "白露", "Juniper"]
        let codes = ["7K3M9Q2D", "H4TW8NXC", "P2R6VJ9E", "M8K2ZQ4T", "C6N3WR7H", "X9D4PF2K"]
        return SamplePostcard.all.enumerated().map { index, sample in
            let offset = offsets[index % offsets.count]
            return SharedPostcard(id: "sample-" + sample.id, nickname: names[index % names.count],
                                  code: codes[index % codes.count], place: sample.place,
                                  point: MapPoint(latitude: center.latitude + offset.0, longitude: center.longitude + offset.1),
                                  taken: sample.date, layout: sample.layout.rawValue,
                                  aspect: Double(PostcardFormat.size.width / PostcardFormat.size.height),
                                  imageURL: nil, sampleName: sample.id)
        }
    }
}
