import Foundation

/// The traveller number on the 街角旅人证: "SC·7K3M-9Q2D". Eight characters from Crockford's base 32 without the
/// ones people misread (0, 1, I, L, O, U), so 30 characters and about 650 billion numbers. It is drawn once from a
/// hash of the app's vendor id, the first-open time and fresh random bytes: nothing about the phone can be read
/// back from it, and the same phone gets a new number after a reinstall unless iCloud brings the old one back.
enum TravellerNumber {
    static let prefix = "SC"
    static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let length = 8

    /// A new number from a seed. Different seeds give unrelated numbers.
    static func make(vendorID: String, firstOpen: Date, random: [UInt8]) -> String {
        var bytes = Array(vendorID.utf8)
        withUnsafeBytes(of: firstOpen.timeIntervalSince1970.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: random)
        var state = fnv1a(bytes)
        var characters: [Character] = []
        for _ in 0 ..< length {
            state = splitMix(&state)
            characters.append(alphabet[Int(state % UInt64(alphabet.count))])
        }
        return String(characters)
    }

    /// A new number with fresh randomness.
    static func make(vendorID: String, firstOpen: Date) -> String {
        var generator = SystemRandomNumberGenerator()
        let random = (0 ..< 16).map { _ in UInt8.random(in: 0 ... 255, using: &generator) }
        return make(vendorID: vendorID, firstOpen: firstOpen, random: random)
    }

    /// "7K3M9Q2D" as it is printed: "SC·7K3M-9Q2D".
    static func formatted(_ code: String) -> String {
        let characters = Array(code)
        guard characters.count == length else { return prefix + "·" + code }
        return prefix + "·" + String(characters[0 ..< 4]) + "-" + String(characters[4 ..< 8])
    }

    /// Reads a code back from anything a person might type: "sc 7k3m 9q2d", "SC·7K3M-9Q2D". Nil if it is not one.
    static func parse(_ text: String) -> String? {
        var cleaned = text.uppercased().filter { $0.isLetter || $0.isNumber }
        if cleaned.hasPrefix(prefix), cleaned.count == length + prefix.count { cleaned.removeFirst(prefix.count) }
        guard cleaned.count == length, cleaned.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return cleaned
    }

    private static func fnv1a(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func splitMix(_ state: inout UInt64) -> UInt64 {
        state = state &+ 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// Rules for nicknames: 1 to 12 characters, no line breaks, nothing from the blocked word list.
enum TravellerName {
    static let maxLength = 12

    enum Problem: Equatable {
        case empty
        case tooLong
        case blocked
    }

    static func cleaned(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return oneLine.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func problem(with text: String) -> Problem? {
        let name = cleaned(text)
        if name.isEmpty { return .empty }
        if name.count > maxLength { return .tooLong }
        if ContentFilter.isBlocked(name) { return .blocked }
        return nil
    }

    /// The letter on the round stamp: the first character, upper-cased for Latin names.
    static func initial(of name: String) -> String {
        guard let first = cleaned(name).first else { return "旅" }
        return String(first).uppercased()
    }

    /// Gentle names for the dice in the nickname field.
    static func random(chinese: Bool, avoiding current: String = "",
                       using generator: inout some RandomNumberGenerator) -> String {
        let pool = chinese ? chineseNames : latinNames
        let choices = pool.filter { $0 != current }
        return choices.randomElement(using: &generator) ?? pool[0]
    }

    static let chineseNames = ["小满", "晚风", "拾光", "南风", "青柠", "雾岛", "半夏", "白露", "星野", "朝颜",
                               "听雨", "知秋", "木槿", "小寒", "鹿鸣", "云边", "海盐", "橘子", "夏至", "初雪"]
    static let latinNames = ["Wren", "Juniper", "Marlowe", "Sora", "Ines", "Fern", "Luca", "Noor", "Elio", "Mika",
                             "Ada", "Rowan", "Kai", "Lumi", "Sage", "Remy", "Iris", "Theo", "Nova", "Yuki"]
}
