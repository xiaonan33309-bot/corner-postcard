import Foundation

/// The check every text goes through before it leaves the phone: nicknames, messages, signatures and place names on
/// postcards put on the shared map. Slurs, sexual words, contact details and links. Latin words are matched as whole
/// words, and Chinese ones with their neighbours in mind, so "Matsushita", "reputation" and "妈妈的味道" pass.
enum ContentFilter {
    static func isBlocked(_ text: String) -> Bool {
        // Full-width letters, digits and punctuation become the ordinary ones.
        let plain = text.precomposedStringWithCompatibilityMapping.lowercased()
        return hasBlockedWord(plain) || looksLikeContact(plain) || hasPhoneNumber(plain)
    }

    // MARK: Words

    /// A word of a script without spaces. `notAfter` and `notBefore` are neighbours that make it harmless.
    private struct Rule {
        let word: String
        var notAfter = ""
        var notBefore = ""
        /// Only at the start of the text or after one of these (or punctuation).
        var onlyAfter: String?

        init(_ word: String, notAfter: String = "", notBefore: String = "", onlyAfter: String? = nil) {
            self.word = word
            self.notAfter = notAfter
            self.notBefore = notBefore
            self.onlyAfter = onlyAfter
        }
    }

    private static let rules: [Rule] = [
        // Chinese, simplified and traditional
        Rule("傻逼"), Rule("煞笔"), Rule("操你", notAfter: "体體做早"), Rule("草你妈"), Rule("草你媽"), Rule("你妈逼"),
        // "妈妈的味道", "我妈的生日" are fine; "他妈的" and a bare "妈的" are not.
        Rule("妈的", onlyAfter: "他你她"), Rule("媽的", onlyAfter: "他你她"),
        Rule("贱人", notAfter: "贵下"), Rule("賤人", notAfter: "貴下"), Rule("婊子"),
        Rule("去死", notBefore: "海亡"), Rule("滚蛋"), Rule("滾蛋"), Rule("约炮"), Rule("約炮"), Rule("裸聊"), Rule("嫖"),
        // "景色情调", "夜色情怀" only join across two words.
        Rule("色情", notAfter: "景夜月天春秋冬夏暮彩颜顏本绿綠蓝藍红紅黄黃金银銀特山湖海水灯燈霞古暖冷", notBefore: "调調怀懷绪緒侣侶"),
        Rule("赌博"), Rule("賭博"), Rule("毒品"), Rule("法轮功"), Rule("法輪功"), Rule("自杀"), Rule("自殺"),
        // Japanese
        Rule("死ね", notBefore: "な"), Rule("ばかやろう"), Rule("馬鹿野郎"), Rule("バカ野郎"), Rule("援交"), Rule("まんこ"), Rule("ちんこ"),
        // Korean
        Rule("씨발"), Rule("병신"), Rule("개새끼"),
    ]

    /// Latin words matched whole.
    private static let words: Set<String> = [
        "shit", "shits", "shitty", "bullshit", "bitch", "bitches", "cunt", "cunts", "whore", "whores", "slut", "sluts",
        "porn", "porno", "pornhub", "nude", "nudes", "sex", "xxx", "rape", "asshole",
        "puta", "putas", "puto", "putos", "merde", "salope", "encule", "enculé", "cazzo", "stronzo", "porra", "scheisse", "fotze",
    ]
    /// Latin pieces that mean nothing else wherever they appear.
    private static let pieces = ["fuck", "nigger", "faggot", "vaffancul", "caralho", "scheiß", "motherf"]

    private static func hasBlockedWord(_ text: String) -> Bool {
        // Spaces and dots people put in to slip past are dropped.
        let squeezed = Array(text.filter { !$0.isWhitespace && !".·-_*~".contains($0) })
        for rule in rules where matches(rule, in: squeezed) { return true }
        let joined = String(squeezed)
        if pieces.contains(where: joined.contains) || joined.contains("killyourself") { return true }
        let tokens = latinTokens(text)
        if tokens.contains(where: words.contains) { return true }
        // "s h i t": single letters in a row are read as one word.
        var run = ""
        for token in tokens + ["  "] {
            if token.count == 1 { run += token; continue }
            if words.contains(run) { return true }
            run = ""
        }
        return false
    }

    private static func matches(_ rule: Rule, in text: [Character]) -> Bool {
        let word = Array(rule.word)
        guard text.count >= word.count else { return false }
        for start in 0 ... (text.count - word.count) where Array(text[start ..< start + word.count]) == word {
            let before = start > 0 ? text[start - 1] : nil
            let end = start + word.count
            let after = end < text.count ? text[end] : nil
            if let before, rule.notAfter.contains(before) { continue }
            if let after, rule.notBefore.contains(after) { continue }
            if let only = rule.onlyAfter, let before, before.isLetter, !only.contains(before) { continue }
            return true
        }
        return false
    }

    private static func latinTokens(_ text: String) -> [String] {
        text.split { !$0.isLetter || $0.unicodeScalars.contains { $0.value >= 0x2E80 } }.map(String.init)
    }

    // MARK: Contact details

    private static let contactPatterns = [
        // Mail addresses, handles and links.
        #"[a-z0-9._%+-]+\s*@\s*[a-z0-9-]+\s*\.\s*[a-z]{2,}"#,
        #"@[a-z0-9_.]{3,}"#,
        #"https?:|www\."#,
        #"(^|[^a-z0-9])[a-z0-9-]*[a-z][a-z0-9-]*\.(com|cn|net|org|io|app|xyz|top|vip|cc|tv|info|shop|site|link|ru)($|[^a-z])"#,
        #"(^|[^a-z])(t|wa|line|bit)\.(me|ly)/"#,
        // Chat apps, and the ways people write "add me".
        #"微\s*信|薇\s*信|威\s*信|weixin|wechat|whats\s*app|telegram|snapchat"#,
        #"加\s*(我\s*)?(v|vx|wx|q|qq)\s*($|[^a-z])"#,
        #"(^|[^a-z])(vx|wx)\s*[:号號]?\s*[a-z0-9]"#,
        #"(qq|扣扣)\s*(号|號|群|[:：]|\d)"#,
        #"line\s*id|kakao\s*(talk|id)|카톡\s*(아이디|id)|(^|[^a-z])(ig|insta|instagram)\s*:"#,
        #"(抖音|小红书|小紅書|手机|手機|电话|電話)\s*(号|號|[:：])"#,
    ].map { try? NSRegularExpression(pattern: $0) }

    private static func looksLikeContact(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return contactPatterns.contains { $0?.firstMatch(in: text, range: range) != nil }
    }

    private static let date = #"(19|20)\d{2}\s*[-./年]\s*\d{1,2}(\s*[-./月]\s*\d{1,2})?|(19|20)\d{2}\s*[-–~]\s*(19|20)\d{2}|\d{1,2}[./]\d{1,2}[./](19|20)\d{2}|\d{1,2}:\d{2}"#

    /// Seven digits or more in a row, also written with spaces, dots or dashes. Dates and times are not numbers to call.
    private static func hasPhoneNumber(_ text: String) -> Bool {
        let rest = text.replacingOccurrences(of: date, with: " / ", options: .regularExpression)
        return rest.range(of: #"\d([ .\-()]{0,2}\d){6,}"#, options: .regularExpression) != nil
    }
}
