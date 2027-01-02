import SwiftUI
import UIKit

/// Saved check-ins in Application Support: an index file plus one JPEG of each anime picture.
@MainActor
final class PostcardStore: ObservableObject {
    enum StoreError: LocalizedError {
        case unwritable
        var errorDescription: String? { String(localized: "存储空间不足，没能保存。") }
    }

    @Published private(set) var cards: [Postcard] = []
    let directory: URL
    /// The highest number ever given out. Numbers are never reused, even after a delete.
    private(set) var lastSerial = 0
    private let images = NSCache<NSString, UIImage>()
    private let thumbnails = NSCache<NSString, UIImage>()

    private struct Index: Codable {
        var lastSerial: Int
        var cards: [Postcard]
        /// Cards in the file that could not be read. Never written.
        var unread = 0

        enum CodingKeys: String, CodingKey { case lastSerial, cards }

        init(lastSerial: Int, cards: [Postcard]) {
            self.lastSerial = lastSerial
            self.cards = cards
        }

        /// One card that can't be read must not take the whole album with it.
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            let read = try box.decode([Readable].self, forKey: .cards)
            cards = read.compactMap(\.card)
            unread = read.count - cards.count
            lastSerial = (try? box.decode(Int.self, forKey: .lastSerial)) ?? 0
        }

        private struct Readable: Decodable {
            let card: Postcard?
            init(from decoder: Decoder) throws { card = try? Postcard(from: decoder) }
        }
    }

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Postcards", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        images.countLimit = 6
        thumbnails.countLimit = 120
        let saved = Self.index(at: indexURL)
        let index = saved ?? Self.index(at: backupURL)
        cards = (index?.cards ?? []).filter { FileManager.default.fileExists(atPath: base.appendingPathComponent($0.artFile).path) }
        lastSerial = max(index?.lastSerial ?? 0, index?.cards.map(\.serial).max() ?? 0)
        let known = Set(cards.flatMap(\.files))
        if let saved, saved.unread == 0 {
            // Only with an index that was read whole: pictures no card points to, left by a save that failed half way.
            Self.removePictures(in: base, except: known)
        } else if rebuild(besides: known) || saved == nil && index != nil {
            try? save()
        }
        // Pictures left in the trash by a delete that was never undone.
        try? FileManager.default.removeItem(at: base.appendingPathComponent("Trash", isDirectory: true))
    }

    private static func index(at url: URL) -> Index? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.postcards.decode(Index.self, from: $0) }
    }

    /// The list of cards is damaged or lost, but the pictures are still here: each one becomes a card again, dated by
    /// its file. The words are gone, the pictures never are.
    private func rebuild(besides known: Set<String>) -> Bool {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".jpg") && !known.contains($0) }
        let found = names.map { name -> (name: String, date: Date) in
            let values = try? directory.appendingPathComponent(name).resourceValues(forKeys: [.creationDateKey])
            return (name, values?.creationDate ?? Date())
        }.sorted { $0.date < $1.date }
        for item in found {
            lastSerial += 1
            var card = Postcard(serial: lastSerial, created: item.date, artFile: item.name)
            let photo = (item.name as NSString).deletingPathExtension + ".photo"
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(photo).path) { card.photoFile = photo }
            cards.append(card)
        }
        cards = Self.sorted(cards)
        return !found.isEmpty
    }

    private static func sorted(_ cards: [Postcard]) -> [Postcard] {
        cards.sorted { ($0.created, $0.serial) > ($1.created, $1.serial) }
    }

    /// The card made last, whatever date its photo carries.
    var latest: Postcard? { cards.max { $0.serial < $1.serial } }

    private static func removePictures(in folder: URL, except kept: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where (name.hasSuffix(".jpg") || name.hasSuffix(".photo")) && !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The picture as stored: JPEG at quality 0.92. Slow for a full-size drawing, so call it off the main thread.
    nonisolated static func encoded(_ art: CGImage) -> Data? {
        UIImage(cgImage: art).jpegData(compressionQuality: 0.92)
    }

    private var indexURL: URL { directory.appendingPathComponent("postcards.json") }
    /// The list as it was before the last change.
    private var backupURL: URL { directory.appendingPathComponent("postcards.backup.json") }

    var nextSerial: Int { lastSerial + 1 }

    /// Saves a new check-in from a freshly drawn picture.
    @discardableResult
    func add(art: CGImage, date: Date = Date(), layout: PostcardLayout = .scenic, location: GeoPoint? = nil) throws -> Postcard {
        try add(art: art, encoded: Self.encoded(art), date: date, layout: layout, location: location)
    }

    /// Saves a new check-in whose picture was already encoded with `encoded(_:)`.
    @discardableResult
    func add(art: CGImage, encoded data: Data?, original: Data? = nil, look: ToneLook? = nil, date: Date = Date(),
             layout: PostcardLayout = .scenic, location: GeoPoint? = nil) throws -> Postcard {
        let name = UUID().uuidString
        let file = name + ".jpg"
        let image = UIImage(cgImage: art)
        guard let data else { throw StoreError.unwritable }
        do {
            try data.write(to: directory.appendingPathComponent(file), options: .atomic)
        } catch {
            throw StoreError.unwritable
        }
        var card = Postcard(serial: nextSerial, created: date, layout: layout, artFile: file)
        // The original photo is kept as the camera encoded it (HEIF or JPEG); without it the card still works.
        if let original {
            let photoFile = name + ".photo"
            if (try? original.write(to: directory.appendingPathComponent(photoFile), options: .atomic)) != nil {
                card.photoFile = photoFile
            }
        }
        card.look = look
        card.location = location
        lastSerial = card.serial
        images.setObject(image, forKey: file as NSString)
        // An imported photo keeps its own date and takes its place among the others.
        cards = Self.sorted(cards + [card])
        do {
            try save()
        } catch {
            cards.removeAll { $0.id == card.id }
            for name in card.files { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            throw error
        }
        return card
    }

    /// Changes a saved card. False when the index could not be written (the change stays until the app quits).
    @discardableResult
    func update(_ card: Postcard) -> Bool {
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return true }
        cards[index] = card
        return (try? save()) != nil
    }

    func delete(_ card: Postcard) {
        purge(remove([card]))
    }

    /// Cards taken out of the album but not yet gone: their pictures wait in the trash folder until `purge`,
    /// so a delete can be undone for a few seconds.
    struct Removed: Equatable {
        let cards: [Postcard]
    }

    private var trashURL: URL { directory.appendingPathComponent("Trash", isDirectory: true) }

    /// Takes cards out of the album and keeps their pictures aside. Call `restore` to undo or `purge` to finish.
    func remove(_ removing: [Postcard]) -> Removed {
        let ids = Set(removing.map(\.id))
        let taken = cards.filter { ids.contains($0.id) }
        guard !taken.isEmpty else { return Removed(cards: []) }
        try? FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
        for card in taken {
            images.removeObject(forKey: card.artFile as NSString)
            thumbnails.removeObject(forKey: card.artFile as NSString)
            for name in card.files {
                let target = trashURL.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.moveItem(at: directory.appendingPathComponent(name), to: target)
            }
        }
        cards.removeAll { ids.contains($0.id) }
        try? save()
        return Removed(cards: taken)
    }

    /// Puts removed cards back where they were, newest first.
    func restore(_ removed: Removed) {
        let present = Set(cards.map(\.id))
        var back: [Postcard] = []
        for card in removed.cards where !present.contains(card.id) {
            let source = trashURL.appendingPathComponent(card.artFile)
            guard (try? FileManager.default.moveItem(at: source, to: directory.appendingPathComponent(card.artFile))) != nil else { continue }
            var card = card
            if let photoFile = card.photoFile,
               (try? FileManager.default.moveItem(at: trashURL.appendingPathComponent(photoFile),
                                                  to: directory.appendingPathComponent(photoFile))) == nil {
                card.photoFile = nil
            }
            back.append(card)
        }
        guard !back.isEmpty else { return }
        cards = Self.sorted(cards + back)
        try? save()
    }

    /// Deletes the pictures of removed cards for good.
    func purge(_ removed: Removed) {
        for card in removed.cards {
            for name in card.files { try? FileManager.default.removeItem(at: trashURL.appendingPathComponent(name)) }
        }
    }

    /// The original camera photo, as the camera encoded it, read off the main thread. Nil when the card has none.
    func originalPhoto(for card: Postcard) async -> Data? {
        guard let photoFile = card.photoFile else { return nil }
        let url = directory.appendingPathComponent(photoFile)
        return await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    /// What 存调色照片 saves: the whole camera photo at full size, in the colours the drawing screen showed.
    /// A photo taken without AI 构图 has no look of its own and gets the one AI 构图 would have chosen.
    func tonedPhoto(for card: Postcard) async -> Data? {
        guard let original = await originalPhoto(for: card) else { return nil }
        let look = card.look
        return await Task.detached(priority: .userInitiated) {
            ToneRenderer.developed(original, look: look ?? ToneRenderer.suggestedLook(for: original))
        }.value
    }

    /// The full picture, for the open postcard. A few recent ones stay cached.
    func art(for card: Postcard) -> UIImage? {
        if let cached = images.object(forKey: card.artFile as NSString) { return cached }
        guard let image = UIImage(contentsOfFile: directory.appendingPathComponent(card.artFile).path) else { return nil }
        images.setObject(image, forKey: card.artFile as NSString)
        return image
    }

    /// The full picture decoded off the main thread, so opening a card does not stall scrolling.
    func loadArt(for card: Postcard) async -> UIImage? {
        if let cached = images.object(forKey: card.artFile as NSString) { return cached }
        let url = directory.appendingPathComponent(card.artFile)
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            UIImage(contentsOfFile: url.path)?.preparingForDisplay()
        }.value
        if let decoded { images.setObject(decoded, forKey: card.artFile as NSString) }
        return decoded
    }

    /// A small copy for the album grid.
    func cachedThumbnail(for card: Postcard) -> UIImage? {
        thumbnails.object(forKey: card.artFile as NSString)
    }

    /// Decodes a small copy off the main thread. Sizes other than the grid's are cached apart from it.
    /// `cached` false leaves it out of the album's cache, for callers that keep it themselves.
    func thumbnail(for card: Postcard, longEdge: Int = 640, cached keeps: Bool = true) async -> UIImage? {
        let key = (longEdge == 640 ? card.artFile : card.artFile + "@" + String(longEdge)) as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        let url = directory.appendingPathComponent(card.artFile)
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (try? PhotoInput.uprightImage(from: data, longEdge: longEdge)).map { UIImage(cgImage: $0) }
        }.value
        if let decoded, keeps { thumbnails.setObject(decoded, forKey: key) }
        return decoded
    }

    private func save() throws {
        do {
            let data = try JSONEncoder.postcards.encode(Index(lastSerial: lastSerial, cards: cards))
            // Only a list that can be read is worth keeping as the backup.
            if let old = try? Data(contentsOf: indexURL), (try? JSONDecoder.postcards.decode(Index.self, from: old))?.unread == 0 {
                try? old.write(to: backupURL, options: .atomic)
            }
            try data.write(to: indexURL, options: .atomic)
        } catch {
            throw StoreError.unwritable
        }
    }
}

extension JSONEncoder {
    static var postcards: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var postcards: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// The sender's signature: a typed name drawn in a script face, or a hand-drawn one made with Apple Pencil or a finger.
@MainActor
final class SignatureStore: ObservableObject {
    @Published var name: String {
        didSet { defaults.set(name, forKey: Self.nameKey) }
    }
    @Published private(set) var drawn: UIImage?
    private let defaults: UserDefaults
    private let fileURL: URL
    private static let nameKey = "signature.name"

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("signature.png")
        name = defaults.string(forKey: Self.nameKey) ?? ""
        drawn = UIImage(contentsOfFile: fileURL.path)
    }

    func setDrawn(_ image: UIImage?) {
        drawn = image
        if let data = image?.pngData() {
            try? data.write(to: fileURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }
}
