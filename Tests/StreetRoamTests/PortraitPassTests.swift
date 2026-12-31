import CoreGraphics
import CoreImage
import CoreML
import XCTest
@testable import StreetRoam

final class PortraitPassTests: XCTestCase {
    func testOnlyWhenThePackSaysSo() {
        XCTAssertFalse(PortraitPass.isAvailable(params: [:]))
        XCTAssertFalse(PortraitPass.isAvailable(params: ["portrait": 0]))
        XCTAssertTrue(PortraitPass.isAvailable(params: ["portrait": 1]))
    }

    func testSquareSitsAroundTheFaceInsideTheCanvas() {
        // A face in the middle of a 768 x 1024 portrait canvas, 200 px tall (Vision: origin bottom left).
        let face = CGRect(x: 284.0 / 768, y: 1 - 500.0 / 1024, width: 200.0 / 768, height: 200.0 / 1024)
        let crops = PortraitPass.crops(faces: [face], width: 768, height: 1024)
        XCTAssertEqual(crops.count, 1)
        let crop = crops[0]
        XCTAssertEqual(crop.side, 480)
        XCTAssertGreaterThanOrEqual(crop.x, 0)
        XCTAssertLessThanOrEqual(crop.x + crop.side, 768)
        XCTAssertLessThanOrEqual(crop.y + crop.side, 1024)
        // The face is inside the square, a little above its centre (shoulders below).
        XCTAssertGreaterThan(crop.faceX, 0)
        XCTAssertLessThan(crop.faceX + crop.faceWidth, Double(crop.side))
        XCTAssertLessThan(crop.faceY + crop.faceHeight / 2, Double(crop.side) / 2)
    }

    func testEdgeFacesAreShiftedInAndTinyFacesSkipped() {
        let corner = CGRect(x: 0, y: 1 - 300.0 / 768, width: 250.0 / 1024, height: 300.0 / 768)
        let tiny = CGRect(x: 0.5, y: 0.5, width: 0.03, height: 0.04)
        let crops = PortraitPass.crops(faces: [tiny, corner], width: 1024, height: 768)
        XCTAssertEqual(crops.count, 1, "a face that would be blown up from a few pixels is left to the tiles")
        XCTAssertEqual(crops[0].x, 0)
        XCTAssertEqual(crops[0].y, 0)
        XCTAssertLessThanOrEqual(crops[0].side, 768)
    }

    func testLargestFacesFirstAndAtMostFour() {
        let faces = (0 ..< 6).map { CGRect(x: Double($0) * 0.15, y: 0.4, width: 0.1 + Double($0) * 0.005, height: 0.25) }
        let crops = PortraitPass.crops(faces: faces, width: 1024, height: 1024)
        XCTAssertEqual(crops.count, PortraitPass.maxFaces)
        XCTAssertGreaterThan(crops[0].faceWidth, crops[3].faceWidth)
    }

    func testMaskIsFullOnTheFaceAndZeroAtTheSquareEdge() {
        let crop = PortraitPass.Crop(x: 0, y: 0, side: 300, faceX: 100, faceY: 80, faceWidth: 100, faceHeight: 120)
        let mask = PortraitPass.mask(crop)
        XCTAssertEqual(mask[(80 + 60) * 300 + 150], 1, accuracy: 1e-4)
        XCTAssertEqual(mask[0], 0)
        XCTAssertEqual(mask[299 * 300 + 299], 0)
        for column in 0 ..< 300 { XCTAssertEqual(mask[column], 0, "top row") }
    }

    func testDarkSkinIsNotDrawnLight() {
        let crop = PortraitPass.Crop(x: 0, y: 0, side: 64, faceX: 16, faceY: 16, faceWidth: 32, faceHeight: 32)
        let photo = [UInt8](repeating: 70, count: 64 * 64 * 4)
        var drawn = [UInt8](repeating: 190, count: 64 * 64 * 4)
        let factor = PortraitPass.keepSkinDark(&drawn, photo: photo, side: 64, crop: crop)
        XCTAssertLessThan(factor, 1)
        XCTAssertEqual(PortraitPass.faceLuma(drawn, side: 64, crop: crop), 70 + PortraitPass.maxLighter, accuracy: 1.5)
        // A gently lighter drawing is left as it is.
        var gentle = [UInt8](repeating: 95, count: 64 * 64 * 4)
        XCTAssertEqual(PortraitPass.keepSkinDark(&gentle, photo: photo, side: 64, crop: crop), 1)
        XCTAssertEqual(gentle[0], 95)
    }

    func testBlendKeepsTheCanvasOutsideTheMask() {
        let crop = PortraitPass.Crop(x: 10, y: 10, side: 40, faceX: 12, faceY: 10, faceWidth: 16, faceHeight: 16)
        var canvas = [UInt8](repeating: 20, count: 100 * 80 * 4)
        let piece = [UInt8](repeating: 220, count: 40 * 40 * 4)
        PortraitPass.blend(&canvas, width: 100, piece: piece, crop: crop, mask: PortraitPass.mask(crop))
        XCTAssertEqual(canvas[(5 * 100 + 5) * 4], 20)
        XCTAssertEqual(canvas[((10 + 18) * 100 + 10 + 20) * 4], 220)
        XCTAssertEqual(PortraitPass.resized(piece, from: 40, to: 20).count, 20 * 20 * 4)
    }

    /// A small face keeps the fine lines it was drawn with, in the right place; on the canvas they would be averaged away.
    func testASmallFaceKeepsItsDrawnDetailOnTheFinishedPicture() throws {
        let crop = PortraitPass.Crop(x: 50, y: 10, side: 40, faceX: 12, faceY: 10, faceWidth: 16, faceHeight: 16)
        // Black and white stripes, 4 of the 256 drawn pixels wide: less than one canvas pixel, 2.5 finished ones.
        var stripes = [UInt8](repeating: 255, count: 256 * 256 * 4)
        for i in 0 ..< 256 * 256 where (i % 256) / 4 % 2 == 0 { for c in 0 ..< 3 { stripes[i * 4 + c] = 0 } }
        let face = PortraitPass.Closeup(crop: crop, pixels: stripes, tile: 256, mask: PortraitPass.mask(crop))
        let grey = try XCTUnwrap(TurboTiles.pixelBuffer([UInt8](repeating: 128, count: 400 * 320 * 4), width: 400, height: 320))
        let picture = CIImage(cvPixelBuffer: grey)

        func reds(_ image: CIImage, row: Int, _ columns: Range<Int>) throws -> [Int] {
            let made = try XCTUnwrap(CIContext().createCGImage(image, from: CGRect(x: 0, y: 0, width: 400, height: 320),
                                                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
            let pixels = try XCTUnwrap(DarkLift.rgba(made, width: 400, height: 320))
            return columns.map { Int(pixels[(row * 400 + $0) * 4]) }
        }
        let laid = PortraitPass.laid([face], over: picture, width: 100, height: 80)
        XCTAssertEqual(laid.extent, picture.extent)
        // The face's middle is at canvas (70, 28), so at (280, 112) here.
        let middle = try reds(laid, row: 112, 270 ..< 290)
        XCTAssertGreaterThan(try XCTUnwrap(middle.max()) - (try XCTUnwrap(middle.min())), 150)
        for value in try reds(laid, row: 320 - 112, 270 ..< 290) + reds(laid, row: 112, 100 ..< 120) {
            XCTAssertEqual(value, 128, accuracy: 3, "nothing elsewhere")
        }

        // Too large to gain from it, or switched off by the manifest: left as the canvas has it.
        var numbers = PortraitPass.Numbers()
        numbers.maxStretch = 0.5
        for value in try reds(PortraitPass.laid([face], over: picture, width: 100, height: 80, numbers: numbers), row: 112, 270 ..< 290) {
            XCTAssertEqual(value, 128, accuracy: 3)
        }
    }

    /// The two functions of one file are kept apart in the cache, and releasing the file lets both go but no other.
    func testReleasingAModelLetsGoOfOnlyThatFile() throws {
        let sharpen = try XCTUnwrap(ModelLibrary.shared.url(for: BundledStudentRenderer.sharpenResource))
        let adjust = try XCTUnwrap(ModelLibrary.shared.url(for: "ViewAdjustNet"))
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        if #available(iOS 18.0, *) {
            XCTAssertEqual(LoadedModels.key(sharpen, PortraitPass.configuration()), sharpen.path + "#portrait")
        }
        LoadedModels.releaseAll()
        let first = try LoadedModels.model(at: sharpen, configuration: configuration)
        let other = try LoadedModels.model(at: adjust, configuration: configuration)
        XCTAssertTrue(try LoadedModels.model(at: sharpen, configuration: configuration) === first)
        LoadedModels.release(sharpen)
        XCTAssertFalse(try LoadedModels.model(at: sharpen, configuration: configuration) === first)
        XCTAssertTrue(try LoadedModels.model(at: adjust, configuration: configuration) === other)
        LoadedModels.releaseAll()
    }
}
