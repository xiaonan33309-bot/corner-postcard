import Foundation

/// What the album shows: filters, search, month chapters, places and the numbers in its header.
/// Pure values, so the album's grouping is tested without any screen.
struct AlbumFilter: Equatable {
    var sky: SkyTime?
    var layout: PostcardLayout?
    /// Only cards with a message the person wrote themselves (not the default one the app wrote).
    var writtenOnly = false
    /// Words to look for in the place and the message.
    var query = ""

    var isActive: Bool { sky != nil || layout != nil || writtenOnly }

    func matches(_ card: Postcard, calendar: Calendar = .current) -> Bool {
        if let sky, SkyTime.at(card.created, calendar: calendar) != sky { return false }
        if let layout, card.layout != layout { return false }
        if writtenOnly && !card.hasOwnMessage { return false }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            let haystack = card.place + " " + card.message
            return words.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
        }
        return true
    }
}

/// One chapter of the album: every card of a calendar month, newest first.
struct AlbumMonth: Identifiable, Equatable {
    let year: Int
    let month: Int
    let cards: [Postcard]

    var id: Int { year * 100 + month }
}

/// Cards that share a place name, like one page of a 風景印帳.
struct AlbumPlace: Identifiable, Equatable {
    /// The place name, or nil for cards that have none yet.
    let name: String?
    let cards: [Postcard]

    var id: String { name ?? "" }
    var newest: Date { cards.map(\.created).max() ?? .distantPast }
    var oldest: Date { cards.map(\.created).min() ?? .distantPast }
}

enum AlbumIndex {
    static func months(_ cards: [Postcard], calendar: Calendar = .current) -> [AlbumMonth] {
        var order: [Int] = []
        var grouped: [Int: [Postcard]] = [:]
        for card in cards.sorted(by: newestFirst) {
            let parts = calendar.dateComponents([.year, .month], from: card.created)
            let key = (parts.year ?? 0) * 100 + (parts.month ?? 0)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(card)
        }
        return order.map { AlbumMonth(year: $0 / 100, month: $0 % 100, cards: grouped[$0] ?? []) }
    }

    /// Places with the most recent visit first; cards without a name come last, in one group.
    static func places(_ cards: [Postcard]) -> [AlbumPlace] {
        var named: [String: [Postcard]] = [:]
        var keys: [String: String] = [:]
        var unnamed: [Postcard] = []
        for card in cards.sorted(by: newestFirst) {
            let name = card.place.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                unnamed.append(card)
                continue
            }
            let key = name.lowercased()
            if keys[key] == nil { keys[key] = name }
            named[key, default: []].append(card)
        }
        var result = named.map { AlbumPlace(name: keys[$0.key], cards: $0.value) }
            .sorted { $0.newest > $1.newest }
        if !unnamed.isEmpty { result.append(AlbumPlace(name: nil, cards: unnamed)) }
        return result
    }

    /// How many different places have a name.
    static func placeCount(_ cards: [Postcard]) -> Int {
        Set(cards.map { $0.place.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }).count
    }

    static func newestFirst(_ a: Postcard, _ b: Postcard) -> Bool {
        (a.created, a.serial) > (b.created, b.serial)
    }
}
