import CoreGraphics
import XCTest
@testable import StreetRoam

final class PictureFocusTests: XCTestCase {
    private let tall = CGSize(width: 1536, height: 2048), wide = CGSize(width: 2048, height: 1536)
    private let middle = CGPoint(x: 0.5, y: 0.5)

    /// How much of a head the worst front shows, 0 to 1.
    private func leastShown(_ face: CGRect, focus: CGPoint, image: CGSize) -> CGFloat {
        let head = PostmarkPlacement.head(of: face).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return PictureFocus.windows.map { size in
            let window = CGRect(origin: .zero, size: size)
            let box = PostmarkPlacement.shown(head, window: window, image: image, focus: focus)
            let seen = box.intersection(window)
            return seen.isNull ? 0 : seen.width * seen.height / (box.width * box.height)
        }.min() ?? 0
    }

    func testAHeadNearTheTopIsNotCutOff() {
        let face = CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.08)
        XCTAssertLessThan(leastShown(face, focus: middle, image: tall), 0.5, "the middle cuts it")
        let focus = PictureFocus.keeping([face], from: middle, image: tall)
        XCTAssertEqual(leastShown(face, focus: focus, image: tall), 1, accuracy: 0.001)
        XCTAssertEqual(focus.x, 0.5, "nothing to move across")
    }

    func testEveryPlaceOfAFaceIsShownWhole() {
        for image in [tall, wide] {
            for x in stride(from: 0.0, through: 0.9, by: 0.1) {
                for y in stride(from: 0.0, through: 0.9, by: 0.1) {
                    let face = CGRect(x: x, y: y, width: 0.1, height: 0.1)
                    let focus = PictureFocus.keeping([face], from: CGPoint(x: 0.9, y: 0.1), image: image)
                    XCTAssertEqual(leastShown(face, focus: focus, image: image), 1, accuracy: 0.001, "\(x), \(y)")
                }
            }
        }
    }

    func testStaysWhereEverybodyIsShown() {
        XCTAssertEqual(PictureFocus.keeping([], from: CGPoint(x: 0.2, y: 0.8), image: tall), CGPoint(x: 0.2, y: 0.8))
        let face = CGRect(x: 0.45, y: 0.46, width: 0.08, height: 0.06)
        XCTAssertEqual(PictureFocus.keeping([face], from: middle, image: tall), middle)
        // The focus of a corner is kept as it is, too: the picture's edge already stops it.
        let corner = CGRect(x: 0.1, y: 0.1, width: 0.05, height: 0.05)
        XCTAssertEqual(PictureFocus.keeping([corner], from: .zero, image: tall), .zero)
    }

    func testTheLargerFaceCountsWhenBothDoNotFit() {
        let near = CGRect(x: 0.4, y: 0.05, width: 0.2, height: 0.15), far = CGRect(x: 0.4, y: 0.85, width: 0.05, height: 0.04)
        let focus = PictureFocus.keeping([far, near], from: middle, image: tall)
        XCTAssertEqual(leastShown(near, focus: focus, image: tall), 1, accuracy: 0.001)
    }

    func testAFaceLargerThanTheWindowIsCentred() {
        let face = CGRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)
        let head = PostmarkPlacement.head(of: face)
        XCTAssertEqual(PictureFocus.keeping([face], from: CGPoint(x: 0.5, y: 0.9), image: tall).y, head.midY, accuracy: 0.001)
    }
}
