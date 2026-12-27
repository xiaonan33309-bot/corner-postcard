#if DEBUG
import XCTest
@testable import StreetRoam

final class PlaceWordsTests: XCTestCase {
    func testEveryLineFitsThePostcardAndLeavesPeopleOut() {
        let all = PlaceWords.Setting.allCases.flatMap(PlaceWords.lines(for:))
        XCTAssertEqual(Set(all).count, all.count, "no line twice")
        for line in all {
            XCTAssertEqual(MessageSampler.tidy(line), line, "\(line.count) characters")
            XCTAssertFalse(PlaceWords.speaksOfPerson(line), line)
        }
    }

    func testRemarksOnPeopleAreFound() {
        for text in ["嘴角微张，像刚吃完一样。", "他眼睛看着镜头，嘴唇微张。", "眼镜框压着眉骨，像在想什么。",
                     "门边站着一位姑娘，风吹动她的头发。", "那人的头发被风吹乱，没有回头。", "外套扣得紧，像握住了什么。",
                     "眼睛看着前方，你要是看见，会说它太亮了。"] {
            XCTAssertTrue(PlaceWords.speaksOfPerson(text), text)
        }
        for text in ["路灯照着路面，影子拉得很长。有人走过，脚步轻。", "路边一只猫睡在太阳里，它眼睛也不睁。", "猫的眼睛很亮，像两粒小豆。",
                     "我看了一眼，其他的船都走了。", "山不说话，云从山腰过去，又回来。"] {
            XCTAssertFalse(PlaceWords.speaksOfPerson(text), text)
        }
    }

    func testSmallPassersByDoNotMakeAPhotoOfPeople() {
        func box(_ height: Double) -> CGRect { CGRect(x: 0.4, y: 0.2, width: 0.1, height: height) }
        XCTAssertTrue(PlaceWords.isOfPeople(faces: [box(0.3)], bodies: []))
        XCTAssertTrue(PlaceWords.isOfPeople(faces: [], bodies: [box(0.7)]))
        XCTAssertFalse(PlaceWords.isOfPeople(faces: [box(0.02)], bodies: [box(0.15)]))
        XCTAssertFalse(PlaceWords.isOfPeople(faces: [], bodies: []))
    }

    func testTheNextLineIsAnotherOneOfTheSameSetting() {
        var random = SeededRandom(seed: 4)
        for setting in PlaceWords.Setting.allCases {
            let allowed = PlaceWords.lines(for: setting) + PlaceWords.lines(for: .anywhere)
            var last: String?
            for _ in 0 ..< 200 {
                let line = PlaceWords.line(for: setting, after: last, using: &random)
                XCTAssertNotEqual(line, last)
                XCTAssertTrue(allowed.contains(line))
                last = line
            }
        }
    }
}
#endif
