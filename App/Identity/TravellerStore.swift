import Foundation
import Security
import UIKit

/// The person's 街角旅人证: a nickname they chose and a number the app drew for them.
struct Traveller: Codable, Equatable {
    var nickname: String
    /// The eight characters, without "SC·" and the dash.
    var code: String
    var issued: Date
    var number: String { TravellerNumber.formatted(code) }
}

/// Keeps the traveller card so it is asked for once: in the Keychain (survives reinstalls on this phone), in iCloud
/// key-value storage (comes back on a new phone) and in user defaults (fast read at launch).
@MainActor
final class TravellerStore: ObservableObject {
    @Published private(set) var traveller: Traveller?

    private let defaults: UserDefaults
    private let usesSystemStores: Bool
    private static let key = "traveller.card"

    /// `usesSystemStores` false keeps everything in `defaults` only (UI tests and previews).
    init(defaults: UserDefaults = .standard, usesSystemStores: Bool = true) {
        self.defaults = defaults
        self.usesSystemStores = usesSystemStores
        traveller = Self.decode(defaults.data(forKey: Self.key))
        if usesSystemStores {
            if traveller == nil { traveller = Self.decode(Keychain.read(Self.key)) }
            // iCloud may only bring the card a little later on a new phone, or one made earlier on another phone.
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: NSUbiquitousKeyValueStore.default,
                queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.meetCloudCard(changed: true) }
                }
            NSUbiquitousKeyValueStore.default.synchronize()
            meetCloudCard(changed: false)
            if traveller != nil { save() }
        }
    }

    private var observer: NSObjectProtocol?

    private func meetCloudCard(changed: Bool) {
        let cloud = Self.decode(NSUbiquitousKeyValueStore.default.data(forKey: Self.key))
        let kept = Self.merged(own: traveller, cloud: cloud, cloudIsNews: changed)
        guard kept != traveller || kept != cloud else { return }
        traveller = kept
        save()
    }

    /// One person, one card: of two different cards the one issued first stays, so a new phone never replaces the
    /// card the postcards already on the map carry. For the same card a change that just came from iCloud wins.
    static func merged(own: Traveller?, cloud: Traveller?, cloudIsNews: Bool) -> Traveller? {
        guard let own else { return cloud }
        guard let cloud else { return own }
        if own.code == cloud.code { return cloudIsNews ? cloud : own }
        return cloud.issued < own.issued ? cloud : own
    }

    /// The number has been claimed on the shared map; until then it is tried again at every launch.
    var isRegistered: Bool {
        get { traveller != nil && defaults.string(forKey: "traveller.registered") == traveller?.code }
        set { defaults.set(newValue ? traveller?.code : nil, forKey: "traveller.registered") }
    }

    /// A number for the welcome card before the person has confirmed it; the same until they do.
    lazy var proposedCode: String = TravellerNumber.make(
        vendorID: UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString, firstOpen: Date())

    /// Draws another number, when the shared map says the proposed one is taken.
    func redrawCode() {
        proposedCode = TravellerNumber.make(vendorID: UUID().uuidString, firstOpen: Date())
        objectWillChange.send()
    }

    /// Confirms the card from the welcome screen.
    func issue(nickname: String, now: Date = Date()) {
        traveller = Traveller(nickname: TravellerName.cleaned(nickname), code: proposedCode, issued: now)
        save()
    }

    /// Forgets the card here and in iCloud; the welcome screen offers a new one, with another number.
    func remove() {
        isRegistered = false
        traveller = nil
        defaults.removeObject(forKey: Self.key)
        if usesSystemStores {
            Keychain.remove(Self.key)
            NSUbiquitousKeyValueStore.default.removeObject(forKey: Self.key)
            NSUbiquitousKeyValueStore.default.synchronize()
        }
        redrawCode()
    }

    private func save() {
        guard let traveller, let data = try? JSONEncoder().encode(traveller) else { return }
        defaults.set(data, forKey: Self.key)
        guard usesSystemStores else { return }
        Keychain.write(data, for: Self.key)
        NSUbiquitousKeyValueStore.default.set(data, forKey: Self.key)
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    private static func decode(_ data: Data?) -> Traveller? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(Traveller.self, from: data)
    }
}

/// A generic-password Keychain item for this app.
enum Keychain {
    private static let service = "dev.streetroam.walk.traveller"

    static func read(_ account: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func remove(_ account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }

    static func write(_ data: Data, for account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(update) { $1 } as CFDictionary, nil)
        }
    }
}
