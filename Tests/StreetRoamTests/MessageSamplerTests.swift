#if DEBUG
import XCTest
@testable import StreetRoam

final class MessageSamplerTests: XCTestCase {
    private let vocab = ["<pad>", "<bos>", "<eos>", "<unk>", "，", "。", "雨", "停", "了", "我", "走"]

    /// A fake model that always prefers the next character of `script`, then <eos>.
    private func scripted(_ script: [Int]) -> ([Int]) -> [Float] {
        { tokens in
            var scores = [Float](repeating: -10, count: self.vocab.count)
            let index = tokens.count - 1
            scores[index < script.count ? script[index] : MessageSampler.eos] = 10
            return scores
        }
    }

    func testFollowsAConfidentModelAndStopsAtEnd() {
        // 雨停了，我走，雨停了，我走，雨停了，我走。 (21 characters)
        let script = [6, 7, 8, 4, 9, 10, 4, 6, 7, 8, 4, 9, 10, 4, 6, 7, 8, 4, 9, 10, 5]
        var sampler = MessageSampler(vocab: vocab)
        sampler.repetitionPenalty = 1 // the fake repeats on purpose
        var random = SeededRandom(seed: 1)
        XCTAssertEqual(sampler.generate(using: &random, scores: scripted(script)), "雨停了，我走，雨停了，我走，雨停了，我走。")
    }

    func testNeverEndsBeforeTheMinimumLength() {
        let sampler = MessageSampler(vocab: vocab)
        var random = SeededRandom(seed: 3)
        var scores = [Float](repeating: 0, count: vocab.count)
        scores[MessageSampler.eos] = 20
        scores[6] = 1
        let token = sampler.next(after: [MessageSampler.bos, 6, 7], scores: scores, using: &random)
        XCTAssertNotEqual(token, MessageSampler.eos)
        XCTAssertNotEqual(token, MessageSampler.pad)
        XCTAssertNotEqual(token, MessageSampler.unk)
    }

    func testScoresThatAreNotNumbersEndTheMessageInsteadOfCrashing() {
        let sampler = MessageSampler(vocab: vocab)
        var random = SeededRandom(seed: 5)
        let scores = [Float](repeating: .nan, count: vocab.count)
        let path = [MessageSampler.bos] + Array(repeating: 6, count: 25)
        XCTAssertEqual(sampler.next(after: path, scores: scores, using: &random), MessageSampler.eos)
    }

    func testRepeatedCharactersArePenalised() {
        let sampler = MessageSampler(vocab: vocab)
        var scores = [Float](repeating: -10, count: vocab.count)
        scores[6] = 2.0  // 雨, already written
        scores[7] = 1.8  // 停
        var picks = [0, 0]
        var random = SeededRandom(seed: 9)
        for _ in 0 ..< 400 {
            let token = sampler.next(after: [MessageSampler.bos, 6], scores: scores, using: &random)
            if token == 6 { picks[0] += 1 } else if token == 7 { picks[1] += 1 }
        }
        XCTAssertGreaterThan(picks[1], picks[0])
    }

    func testTidyKeepsWholeSentencesOnly() {
        XCTAssertEqual(MessageSampler.tidy("雨停了，石板路还湿着，亮亮地映着一点天光。我慢慢走，怕把"), "雨停了，石板路还湿着，亮亮地映着一点天光。")
        XCTAssertNil(MessageSampler.tidy("雨停了。"), "too short")
        XCTAssertNil(MessageSampler.tidy("雨停了，石板路还湿着，我慢慢走"), "no sentence end")
        XCTAssertNil(MessageSampler.tidy(String(repeating: "雨", count: 60) + "。"), "too long")
    }

    func testSeededRandomRepeats() {
        var a = SeededRandom(seed: 42), b = SeededRandom(seed: 42)
        XCTAssertEqual((0 ..< 5).map { _ in a.next() }, (0 ..< 5).map { _ in b.next() })
    }

    func testUnfinishedEndingsAreCutOff() {
        XCTAssertTrue(MessageSampler.endsOddly("风很轻，这样的颜。"))
        XCTAssertTrue(MessageSampler.endsOddly("我想把。"))
        XCTAssertFalse(MessageSampler.endsOddly("我慢慢走，把这一段路寄给你。"))
        XCTAssertEqual(MessageSampler.tidy("雨停了，石板路还湿着，灯一盏一盏亮起来了。这样的颜。"), "雨停了，石板路还湿着，灯一盏一盏亮起来了。")
    }
}
#endif
