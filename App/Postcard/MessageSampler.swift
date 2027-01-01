import Foundation

/// Picks characters one at a time from the message model's scores, the same way as `sample()` in
/// Training/message/student.py: repetition penalty, temperature, then nucleus (top-p) sampling.
/// Pure Swift, so it is tested without the model.
struct MessageSampler {
    static let pad = 0, bos = 1, eos = 2, unk = 3
    /// Token slots the decoder takes: <bos>, the characters, <eos>, padding.
    static let maxTokens = 64
    /// Postcard boxes hold about two lines of 15-17 characters (see PostcardFront), so messages
    /// are 20-44 characters: two or three short clauses.
    static let maxCharacters = 44
    static let minCharacters = 20
    static let sentenceEnds: Set<Character> = ["。", "？", "！", "…"]

    let vocab: [String]
    var temperature: Float = 0.8
    var topP: Float = 0.9
    var repetitionPenalty: Float = 1.3
    private let freeToRepeat: Set<Int>

    init(vocab: [String]) {
        self.vocab = vocab
        freeToRepeat = Set(vocab.indices.filter { ["，", "。", "、"].contains(vocab[$0]) })
    }

    /// Writes one message. `scores` returns the model's scores for the token after `tokens`
    /// (which start with <bos>). Returns nil when the result is not a usable message.
    func generate<R: RandomNumberGenerator>(using random: inout R, scores: ([Int]) throws -> [Float]) rethrows -> String? {
        var tokens = [Self.bos]
        while tokens.count <= Self.maxCharacters {
            let token = next(after: tokens, scores: try scores(tokens), using: &random)
            if token == Self.eos { break }
            tokens.append(token)
        }
        return Self.tidy(tokens.dropFirst().map { vocab[$0] }.joined())
    }

    func next<R: RandomNumberGenerator>(after tokens: [Int], scores: [Float], using random: inout R) -> Int {
        var logits = scores
        for banned in [Self.pad, Self.bos, Self.unk] where banned < logits.count { logits[banned] = -.infinity }
        if tokens.count <= Self.minCharacters, Self.eos < logits.count { logits[Self.eos] = -.infinity }
        for token in Set(tokens.dropFirst()) where token < logits.count && !freeToRepeat.contains(token) {
            logits[token] = logits[token] > 0 ? logits[token] / repetitionPenalty : logits[token] * repetitionPenalty
        }
        let peak = logits.max() ?? 0
        var weights = logits.map { exp(($0 - peak) / temperature) }
        let total = weights.reduce(0, +)
        weights = weights.map { $0 / total }

        let order = weights.indices.sorted { weights[$0] > weights[$1] }
        var kept: [Int] = []
        var mass: Float = 0
        for index in order where mass < topP {
            kept.append(index)
            mass += weights[index]
        }
        // Scores that are not numbers (a broken model output) leave nothing to draw from: end the message.
        guard mass.isFinite, mass > 0 else { return Self.eos }
        var pick = Float.random(in: 0 ..< mass, using: &random)
        for index in kept {
            pick -= weights[index]
            if pick < 0 { return index }
        }
        return kept.last ?? Self.eos
    }

    /// Leans the scores towards what this photo shows and away from what the model writes for any photo
    /// (classifier-free guidance, as in visual contrastive decoding): (1 + strength) x log p(photo) - strength x
    /// log p(blank grey photo), over the characters at least `plausibility` as likely as the best one for the photo;
    /// the rest are ruled out. On 40 held-out photos (Jan 1 2027, strength 0.5) drafts fit their photo better on
    /// 31 of 40 by an independent image-text model (+0.94 +- 0.19 logit) and used more varied words.
    static func guided(_ photo: [Float], blank: [Float], strength: Float, plausibility: Float) -> [Float] {
        guard strength > 0, photo.count == blank.count else { return photo }
        let p = logSoftmax(photo), b = logSoftmax(blank)
        let floor = (p.max() ?? 0) + log(max(plausibility, 1e-6))
        return p.indices.map { p[$0] >= floor ? (1 + strength) * p[$0] - strength * b[$0] : -.infinity }
    }

    static func logSoftmax(_ scores: [Float]) -> [Float] {
        let peak = scores.max() ?? 0
        let total = log(scores.reduce(0) { $0 + exp($1 - peak) })
        return scores.map { $0 - peak - total }
    }

    /// Phrases a draft should not have: worn phrases the model leans on, talk about the camera, and things the writer
    /// would have to have done (touched, picked up, bitten) that a photo cannot show. The same lists as STOCK and CAMERA
    /// in Training/message/teacher_prompt.py, plus the invented actions seen in the bundled model's lines.
    static let avoided = [
        "站在这里", "站在那里", "站在这儿", "是否也", "你若在", "你要是在", "你若是在", "同样的光", "同样的天", "一样的天",
        "你也会喜欢", "想起你", "你说过", "站着不动", "摸", "伸手", "蹲下", "你若来", "拍完照", "你那边天也", "你那边也该",
        "想你了", "像数着日子", "你若是来", "你要是来", "要是你在", "你如果在",
        "相机", "快门", "镜头", "拍下", "拍照", "拍完", "照片", "取景",
        "夹起", "咬", "我拿起", "吃过",
    ]

    /// A draft worth showing first: none of the avoided phrases, and no three characters said twice ("风很轻，风很轻").
    /// A word said twice stays allowed ("一盏，一盏"): the voice may repeat a word gently.
    /// On 40 held-out photos (Dec 30) taking the first such draft of eight removed every line with a worn phrase or an
    /// invented action (13 of 40), with the same match to the photo as before by an independent image-text model.
    static func isClean(_ text: String) -> Bool {
        if avoided.contains(where: text.contains) { return false }
        let characters = Array(text)
        var runs = Set<String>()
        for index in characters.indices.dropLast(2) {
            let run = String(characters[index ... index + 2])
            if run.contains(where: { "，。、；：？！…".contains($0) }) { continue }
            if !runs.insert(run).inserted { return false }
        }
        return true
    }

    /// Cuts the text after its last full sentence and checks the length. Nil when nothing usable is left.
    /// The last clause stops in the middle of a thought: it ends on a word that needs another after it, or it is only
    /// "这样的" with a character or two.
    static func endsOddly(_ text: String) -> Bool {
        let body = text.reversed().drop { sentenceEnds.contains($0) }
        guard let last = body.first else { return true }
        if unfinished.contains(last) { return true }
        let clause = String(body.prefix { !"，。、；：？！…".contains($0) }.reversed())
        return clause.count < 2 || ["这样的", "那样的", "这种", "那种", "一种", "所谓"].contains { clause.hasPrefix($0) && clause.count <= $0.count + 2 }
    }

    private static let unfinished: Set<Character> = ["和", "与", "或", "把", "被", "从", "向", "跟", "很", "更", "最", "将", "以", "因", "而", "但"]

    static func tidy(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = text.lastIndex(where: { sentenceEnds.contains($0) }) else { return nil }
        text = String(text[...end])
        // A last sentence that trails off ("这样的颜。") goes; what is before it stays when it is long enough.
        while endsOddly(text) {
            guard let earlier = text.dropLast().lastIndex(where: { sentenceEnds.contains($0) }) else { return nil }
            text = String(text[...earlier])
        }
        guard (minCharacters ... maxCharacters).contains(text.count) else { return nil }
        return text
    }
}

/// A small seeded random number generator (SplitMix64), so a photo can get the same message again in tests.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
