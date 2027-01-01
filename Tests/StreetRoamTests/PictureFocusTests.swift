import CoreGraphics
import XCTest
@testable import StreetRoam

final class PictureFocusTests: XCTestCase {
    private let tall = CGSize(width: 1536, height: 2048), wide = CGSize(width: 2048, height: 1536)
    private let scenic = CGSize(width: 186, height: 201), margin = CGSize(width: 300, height: 132)
    private var windows: [CGSize] {
        [scenic, margin, CGSize(width: 304, height: 150), CGSize(width: 158, height: 116), CGSize(width: 220, height: 126),
         CGSize(width: 332, height: 221), CGSize(width: 30, height: 40)]
    }

    private typealias Scene = PictureFocus.Scene

    /// Where a part of the picture lies in a window, 0 to 1 across and down it.
    private func place(_ part: CGRect, in size: CGSize, image: CGSize, scene: Scene) -> CGRect {
        let window = CGRect(origin: .zero, size: size)
        let box = PostmarkPlacement.shown(part, window: window, image: image,
                                          focus: PictureFocus.point(for: size, image: image, scene: scene))
        return CGRect(x: box.minX / size.width, y: box.minY / size.height, width: box.width / size.width, height: box.height / size.height)
    }

    private func isWhole(_ box: CGRect) -> Bool {
        box.minX > -0.001 && box.minY > -0.001 && box.maxX < 1.001 && box.maxY < 1.001
    }

    func testNoFrontCutsAHeadOff() {
        for image in [tall, wide] {
            for size in windows {
                for framed in [false, true] {
                    for x in stride(from: 0.0, through: 0.9, by: 0.1) {
                        for y in stride(from: 0.0, through: 0.9, by: 0.1) {
                            let face = CGRect(x: x, y: y, width: 0.08, height: 0.08)
                            let head = PostmarkPlacement.head(of: face).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                            let scene = Scene(subject: CGPoint(x: 0.9, y: 0.1), faces: [face], framed: framed)
                            XCTAssertTrue(isWhole(place(head, in: size, image: image, scene: scene)), "\(size) \(framed) \(x) \(y)")
                        }
                    }
                }
            }
        }
    }

    func testEyesLieOnTheUpperThirdOfATightWindow() {
        let face = CGRect(x: 0.4, y: 0.4, width: 0.15, height: 0.1)
        let eyes = CGRect(x: 0.47, y: 0.44, width: 0, height: 0)
        for framed in [false, true] {
            XCTAssertEqual(place(eyes, in: margin, image: tall, scene: Scene(faces: [face], framed: framed)).minY, 1 / 3, accuracy: 0.03)
        }
    }

    func testAFramedPictureKeepsItsSubjectOnTheThird() {
        let subject = CGPoint(x: 0.33, y: 0.33), spot = CGRect(origin: subject, size: .zero)
        // The usual front cuts a fifth of the height: centred, the subject stays near its third.
        XCTAssertEqual(PictureFocus.point(for: scenic, image: tall, scene: Scene(subject: subject, framed: true)), CGPoint(x: 0.5, y: 0.5))
        XCTAssertLessThan(place(spot, in: scenic, image: tall, scene: Scene(subject: subject, framed: true)).minY, 0.31)
        XCTAssertGreaterThan(place(spot, in: scenic, image: tall, scene: Scene(subject: subject)).minY, 0.4)
        // The widest window would cut it off there, and moves just far enough.
        let shown = place(spot, in: margin, image: tall, scene: Scene(subject: subject, framed: true)).minY
        XCTAssertGreaterThan(shown, 0.1)
        XCTAssertLessThan(shown, 0.5)
    }

    func testAPhotoThatNobodyFramedIsCentredOnItsSubject() {
        let subject = CGPoint(x: 0.5, y: 0.6)
        XCTAssertEqual(PictureFocus.point(for: margin, image: tall, scene: Scene(subject: subject)).y, 0.6, accuracy: 0.001)
        XCTAssertEqual(PictureFocus.point(for: margin, image: tall, scene: Scene()), CGPoint(x: 0.5, y: 0.5))
    }

    func testSomeoneFarAwayDoesNotTakeThePictureOver() {
        // A tower draws the eye; a passer-by stands a little lower. Both are shown, the tower near the middle.
        let passer = CGRect(x: 0.2, y: 0.5, width: 0.02, height: 0.02)
        let point = PictureFocus.point(for: margin, image: tall, scene: Scene(subject: CGPoint(x: 0.5, y: 0.42), faces: [passer]))
        XCTAssertEqual(point.y, 0.42, accuracy: 0.001)
    }

    func testTheLargerFaceCountsWhenBothDoNotFit() {
        let near = CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.12), far = CGRect(x: 0.4, y: 0.85, width: 0.05, height: 0.04)
        XCTAssertTrue(isWhole(place(PostmarkPlacement.head(of: near), in: margin, image: tall, scene: Scene(faces: [far, near]))))
    }

    func testAHeadLargerThanTheWindowIsCentred() {
        let face = CGRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)
        XCTAssertEqual(PictureFocus.point(for: margin, image: tall, scene: Scene(faces: [face])).y,
                       PostmarkPlacement.head(of: face).midY, accuracy: 0.001)
    }
}
