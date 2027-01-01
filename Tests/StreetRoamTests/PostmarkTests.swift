import CoreGraphics
import Foundation
import XCTest
@testable import StreetRoam

final class PostmarkPlacementTests: XCTestCase {
    private let window = CGRect(x: 0, y: 0, width: 332, height: 221)
    private let spots = [CGRect(x: 262, y: 151, width: 58, height: 58), CGRect(x: 12, y: 151, width: 58, height: 58),
                         CGRect(x: 262, y: 12, width: 58, height: 58), CGRect(x: 12, y: 12, width: 58, height: 58)]
    private let image = CGSize(width: 1536, height: 2048), middle = CGPoint(x: 0.5, y: 0.5)

    private func choose(_ faces: [CGRect], focus: CGPoint? = nil) -> CGRect {
        PostmarkPlacement.choose(spots, window: window, image: image, focus: focus ?? middle, faces: faces)
    }

    /// A face of the picture that lies at a point of the front.
    private func face(at point: CGPoint, side: CGFloat = 20) -> CGRect {
        let whole = PostmarkPlacement.shown(CGRect(x: 0, y: 0, width: 1, height: 1), window: window, image: image, focus: middle)
        return CGRect(x: (point.x - side / 2 - whole.minX) / whole.width, y: (point.y - side / 2 - whole.minY) / whole.height,
                      width: side / whole.width, height: side / whole.height)
    }

    func testStaysInItsUsualPlaceWithoutFacesThere() {
        XCTAssertEqual(choose([]), spots[0])
        XCTAssertEqual(choose([face(at: CGPoint(x: 150, y: 80))]), spots[0])
    }

    func testMovesOffAFace() {
        XCTAssertEqual(choose([face(at: CGPoint(x: 291, y: 180))]), spots[1])
        XCTAssertEqual(choose([face(at: CGPoint(x: 291, y: 180)), face(at: CGPoint(x: 41, y: 180))]), spots[2])
    }

    func testCoversAsLittleAsItCanWhenFacesAreEverywhere() {
        let faces = [CGPoint(x: 291, y: 180), CGPoint(x: 41, y: 180), CGPoint(x: 291, y: 41)].map { face(at: $0, side: 40) }
        XCTAssertEqual(choose(faces + [face(at: CGPoint(x: 66, y: 66), side: 14)]), spots[3])
    }

    func testAFaceOutsideTheCropDoesNotCount() {
        // The front shows the middle of a tall picture: a face at its very top is not on the card.
        let top = CGRect(x: 0.8, y: 0.01, width: 0.08, height: 0.06)
        XCTAssertEqual(choose([top]), spots[0])
        // Moved up, the picture shows it in the top right corner; the usual place is still free.
        XCTAssertEqual(choose([top], focus: CGPoint(x: 0.5, y: 0)), spots[0])
    }

    func testAPersonWithoutAFoundFaceStillHasAHead() throws {
        let body = CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.4)
        XCTAssertEqual(PostmarkPlacement.heads(of: [body], without: [CGRect(x: 0.66, y: 0.38, width: 0.06, height: 0.06)]), [])
        let head = try XCTUnwrap(PostmarkPlacement.heads(of: [body], without: []).first)
        XCTAssertEqual(head.midX, body.midX, accuracy: 0.001)
        XCTAssertGreaterThan(head.minY, body.minY)
        XCTAssertLessThanOrEqual(head.maxY, body.maxY)
        XCTAssertGreaterThan(head.midY, body.midY, "Vision counts from the bottom: the head is in the upper half")
    }

    func testToneReadsThePartUnderTheMark() throws {
        let side = PictureTone.side
        // Dark upper half, light lower half.
        let tone = PictureTone(light: (0 ..< side * side).map { $0 < side * side / 2 ? 0.1 : 0.9 })
        XCTAssertEqual(try XCTUnwrap(tone.mean(in: CGRect(x: 0.2, y: 0, width: 0.3, height: 0.5))), 0.1, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(tone.mean(in: CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.5))), 0.9, accuracy: 0.01)
        XCTAssertNil(tone.mean(in: .null))
        let part = PostmarkPlacement.part(under: spots[0], window: window, image: CGSize(width: 332, height: 221), focus: middle)
        XCTAssertEqual(part.minX, 262 / 332, accuracy: 0.001)
        XCTAssertEqual(part.maxY, 209 / 221, accuracy: 0.001)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

@MainActor
final class PostmarkDrawingTests: XCTestCase {
    private func plain(_ level: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200), format: format).image { context in
            UIColor(white: level, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
        }
    }

    private func front(_ layout: PostcardLayout, art: UIImage, faces: [CGRect] = []) throws -> CGImage {
        let content = PostcardContent(art: art, lineArt: nil, message: "", place: "Downtown E Front St",
                                      date: Date(timeIntervalSince1970: 1_797_000_000), serial: 7, signatureName: "",
                                      signatureImage: nil, showsSignature: false, showsDate: false, showsCode: false,
                                      focus: CGPoint(x: 0.5, y: 0.5), scene: PictureFocus.Scene(faces: faces))
        return try XCTUnwrap(PostcardExporter.image(layout: layout, content: content, width: 1328)?.cgImage)
    }

    /// The darkest and the lightest point (0 to 1) of a rectangle of a front, in its 332 x 221 points.
    private func range(_ image: CGImage, _ area: CGRect) throws -> (Float, Float) {
        let scale = CGFloat(image.width) / 332
        let cut = try XCTUnwrap(image.cropping(to: CGRect(x: area.minX * scale, y: area.minY * scale,
                                                          width: area.width * scale, height: area.height * scale)))
        var pixels = [UInt8](repeating: 0, count: cut.width * cut.height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: cut.width, height: cut.height, bitsPerComponent: 8,
                                                  bytesPerRow: cut.width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        }
        return (Float(try XCTUnwrap(pixels.min())) / 255, Float(try XCTUnwrap(pixels.max())) / 255)
    }

    func testThePostmarkCanBeReadOnDarkAndOnLightPictures() throws {
        // Inside the picture, over the place name's arc.
        let names: [(PostcardLayout, CGRect)] = [(.margin, CGRect(x: 262, y: 90, width: 38, height: 20)),
                                                 (.instant, CGRect(x: 262, y: 114, width: 34, height: 20)),
                                                 (.fullBleed, CGRect(x: 272, y: 155, width: 38, height: 20))]
        for (layout, area) in names {
            for level in [0.08, 0.95] as [CGFloat] {
                let (low, high) = try range(front(layout, art: plain(level)), area)
                XCTAssertGreaterThan(high - low, 0.45, "\(layout) on a picture of light \(level)")
            }
        }
    }

    func testThePostmarkLeavesAFaceFree() throws {
        let art = plain(0.3)
        // Right under the postmark's usual place on the bare picture.
        let face = CGRect(x: 0.84, y: 0.56, width: 0.08, height: 0.06)
        let usual = CGRect(x: 270, y: 160, width: 42, height: 40)
        let (low, high) = try range(front(.fullBleed, art: art), usual)
        XCTAssertGreaterThan(high - low, 0.4)
        let (freeLow, freeHigh) = try range(front(.fullBleed, art: art, faces: [face]), usual)
        XCTAssertLessThan(freeHigh - freeLow, 0.05)
    }

    /// The stamp's holes are cut out of its edge; nothing sticks out of it.
    func testStampEdgeIsCutNotBumped() {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 50)
        let path = PostageStamp.Perforated().path(in: rect)
        XCTAssertFalse(path.contains(CGPoint(x: 2.5, y: -0.7)))
        XCTAssertFalse(path.contains(CGPoint(x: 2.5, y: 0.7)))
        XCTAssertFalse(path.contains(CGPoint(x: 39.3, y: 47.5)))
        XCTAssertTrue(path.contains(CGPoint(x: 5, y: 0.7)))
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 25)))
        XCTAssertEqual(path.boundingRect.width, 40, accuracy: 0.01)
    }
}
#endif
