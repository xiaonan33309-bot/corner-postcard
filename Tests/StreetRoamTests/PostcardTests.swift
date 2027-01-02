#if os(iOS) && DEBUG
import CoreImage
import CoreLocation
import ImageIO
import SwiftUI
import UIKit
import XCTest
@testable import StreetRoam

/// Stands in for the drawing model, which tests leave out: hands the photo back as the drawing.
private struct EchoRenderer: AnimeRendering {
    let identifier = "echo"

    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        progress(1)
        return image
    }
}

@MainActor
final class PostcardTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PostcardTests-" + UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func street(width: Int = 400, height: Int = 300) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.45, green: 0.7, blue: 0.95, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.3, green: 0.3, blue: 0.35, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 3))
        context.setFillColor(red: 0.8, green: 0.55, blue: 0.4, alpha: 1)
        for index in 0 ..< 5 {
            context.fill(CGRect(x: 20 + index * 75, y: height / 3, width: 50, height: 60 + index * 20))
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func content(_ art: UIImage, code: Bool) -> PostcardContent {
        PostcardContent(art: art, lineArt: art.cgImage.flatMap { PostmarkArt.lineArt(from: $0) },
                        message: "下班路上，天空忽然亮得不像话。把这个街角寄给你。", place: "国王大道",
                        date: Date(timeIntervalSince1970: 1_797_000_000), serial: 127, signatureName: "Sam",
                        signatureImage: nil, showsSignature: true, showsDate: true, showsCode: code)
    }

    private func decodedCodes(in image: UIImage) throws -> [String] {
        let input = try XCTUnwrap(CIImage(image: image))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        return detector.features(in: input).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    func testStoreKeepsCheckInsAcrossLaunches() throws {
        let store = PostcardStore(directory: folder)
        let first = try store.add(art: street())
        var second = try store.add(art: street(), layout: .ticket)
        XCTAssertEqual(first.serial, 1)
        XCTAssertEqual(second.serial, 2)
        XCTAssertEqual(store.cards.map(\.id), [second.id, first.id])

        second.message = "给你"
        second.place = "国王大道"
        store.update(second)

        let reopened = PostcardStore(directory: folder)
        XCTAssertEqual(reopened.cards.count, 2)
        XCTAssertEqual(reopened.cards.first?.message, "给你")
        XCTAssertEqual(reopened.cards.first?.layout, .ticket)
        XCTAssertNotNil(reopened.art(for: try XCTUnwrap(reopened.cards.first)))

        reopened.delete(first)
        XCTAssertEqual(PostcardStore(directory: folder).cards.map(\.id), [second.id])
        XCTAssertEqual(PostcardStore(directory: folder).nextSerial, 3)
    }

    /// 存原图 hands the library the camera's own bytes in a file named for what they are, and can fall back to a JPEG
    /// that keeps orientation and date.
    func testOriginalPhotoIsReadyForThePhotoLibrary() throws {
        let taken = "2026:12:24 09:30:00"
        let bytes = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try street(), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]
        ] as [CFString: Any] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let data = bytes as Data

        let file = try PhotoSaver.temporaryFile(for: data)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(file.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: file), data)

        let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(PhotoSaver.jpeg(from: data)) as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 400)
        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, taken)

        XCTAssertThrowsError(try PhotoSaver.temporaryFile(for: Data("not a photo".utf8)))
    }

    /// 存调色照片 saves the whole photo in the colours the drawing screen showed: same size, turn and date, AI 构图's look on it.
    func testTonedPhotoHasTheLookOfTheDrawingScreen() async throws {
        let taken = "2026:12:24 09:30:00"
        let bytes = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try street(), [
            kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken]
        ] as [CFString: Any] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let original = bytes as Data
        let look = ToneLook(contrast: 0.2, vibrance: 0.4)
        let store = PostcardStore(directory: folder)
        let art = try street()
        try store.add(art: art, encoded: PostcardStore.encoded(art), original: original, look: look)
        let card = try XCTUnwrap(PostcardStore(directory: folder).cards.first)
        XCTAssertEqual(card.look, look, "kept across launches")

        let savedData = await store.tonedPhoto(for: card)
        let saved = try XCTUnwrap(savedData)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(saved as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 400)
        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, taken)

        let untouched = await store.originalPhoto(for: card)
        XCTAssertEqual(untouched, original, "存原图 stays the camera's own file")

        // The drawing gets this very picture: the look on the upright photo.
        let shown = try XCTUnwrap(ToneRenderer.apply(look, to: PhotoInput.uprightImage(from: original)))
        let kept = try PhotoInput.uprightImage(from: saved)
        let plain = try PhotoInput.uprightImage(from: original)
        XCTAssertLessThan(try difference(kept, shown), 3)
        XCTAssertGreaterThan(try difference(kept, plain), 4)
    }

    /// A photo taken without AI 构图 still gets colours when it is saved as 存调色照片.
    func testTonedPhotoWithoutALookGetsOne() async throws {
        let bytes = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try street(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let original = bytes as Data
        XCTAssertFalse(ToneRenderer.suggestedLook(for: original).isNone)
        let store = PostcardStore(directory: folder)
        let art = try street()
        try store.add(art: art, encoded: PostcardStore.encoded(art), original: original)
        let card = try XCTUnwrap(store.cards.first)
        XCTAssertNil(card.look)
        let savedData = await store.tonedPhoto(for: card)
        let kept = try PhotoInput.uprightImage(from: XCTUnwrap(savedData))
        XCTAssertGreaterThan(try difference(kept, PhotoInput.uprightImage(from: original)), 1)
    }

    /// Strong contrast deepens shadows and leaves the middle alone, and every step of a dark ramp stays its own step.
    func testContrastKeepsDetailInShadowsAndHighlights() throws {
        for contrast in [0.08, 0.16, 0.26] {
            let curve = (0...100).map { ToneRenderer.contrasted(Double($0) / 100, by: contrast) }
            XCTAssertEqual(curve[0], 0, accuracy: 1e-9)
            XCTAssertEqual(curve[50], 0.5, accuracy: 1e-9)
            XCTAssertEqual(curve[100], 1, accuracy: 1e-9)
            for (darker, lighter) in zip(curve, curve.dropFirst()) { XCTAssertGreaterThan(lighter, darker) }
        }

        // The same through Core Image: eight greys, each a 16-pixel square.
        let greys: [UInt8] = [0, 30, 60, 90, 130, 188, 245, 255]
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 16, bitsPerComponent: 8, bytesPerRow: 512,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, grey) in greys.enumerated() {
            let value = CGFloat(grey) / 255
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: [value, value, value, 1])))
            context.fill(CGRect(x: index * 16, y: 0, width: 16, height: 16))
        }
        let toned = try XCTUnwrap(ToneRenderer.apply(ToneLook(contrast: 0.26), to: XCTUnwrap(context.makeImage())))
        context.draw(toned, in: CGRect(x: 0, y: 0, width: 128, height: 16))
        let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: 512 * 16)
        let got = greys.indices.map { Int(pixels[8 * 512 + ($0 * 16 + 8) * 4]) }
        for (value, wanted) in zip(got, [0, 10, 30, 58, 109, 188, 251, 255]) {
            XCTAssertEqual(Double(value), Double(wanted), accuracy: 3, "\(got)")
        }
    }

    /// Mean difference per colour value, 0 to 255.
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Double {
        func pixels(_ image: CGImage) throws -> [UInt8] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                                  space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: 64 * 64 * 4))
        }
        let (one, two) = (try pixels(a), try pixels(b))
        return zip(one, two).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(one.count)
    }

    /// The camera's original photo is kept with its card, byte for byte, and follows it through delete and undo.
    @MainActor
    func testOriginalPhotoIsKeptWithTheCard() async throws {
        let store = PostcardStore(directory: folder)
        let art = try street()
        let original = Data("original camera file".utf8)
        let card = try store.add(art: art, encoded: PostcardStore.encoded(art), original: original)
        XCTAssertNotNil(card.photoFile)
        let reopened = PostcardStore(directory: folder)
        let saved = try XCTUnwrap(reopened.cards.first)
        let kept = await reopened.originalPhoto(for: saved)
        XCTAssertEqual(kept, original)

        let removed = reopened.remove([saved])
        reopened.restore(removed)
        let back = try XCTUnwrap(reopened.cards.first)
        XCTAssertNotNil(back.photoFile)
        let restored = await reopened.originalPhoto(for: back)
        XCTAssertEqual(restored, original)

        reopened.purge(reopened.remove([back]))
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".photo") }
        XCTAssertEqual(left, [])
        // Imported photos keep no copy.
        XCTAssertNil(try store.add(art: art).photoFile)
    }

    func testSignatureNameAndDrawingPersist() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PostcardTests-" + UUID().uuidString))
        let signature = SignatureStore(defaults: defaults, directory: folder)
        signature.name = "Sam"
        signature.setDrawn(UIImage(cgImage: try street(width: 60, height: 20)))
        let reopened = SignatureStore(defaults: defaults, directory: folder)
        XCTAssertEqual(reopened.name, "Sam")
        XCTAssertNotNil(reopened.drawn)
        reopened.setDrawn(nil)
        XCTAssertNil(SignatureStore(defaults: defaults, directory: folder).drawn)
    }

    func testSharedImagesAre2400PixelsWideAndTheirCodeScans() throws {
        let art = UIImage(cgImage: try street(width: 1200, height: 900))
        for layout in PostcardLayout.allCases {
            let image = try XCTUnwrap(PostcardExporter.image(layout: layout, content: content(art, code: true)))
            let pixels = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(pixels.width, 2400, "\(layout)")
            XCTAssertEqual(pixels.height, Int((2400 * 221 / 332.0).rounded()), accuracy: 1, "\(layout)")
            XCTAssertEqual(try decodedCodes(in: image), [PostmarkArt.downloadURL], "\(layout)")
        }
    }

    func testCodeStillScansOverANightPicture() throws {
        let width = 1200, height = 900
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.04, green: 0.05, blue: 0.12, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.95, green: 0.8, blue: 0.4, alpha: 1)
        for index in 0 ..< 40 {
            context.fill(CGRect(x: (index * 97) % width, y: (index * 53) % height, width: 14, height: 40))
        }
        let art = UIImage(cgImage: try XCTUnwrap(context.makeImage()))
        for layout in PostcardLayout.allCases {
            let image = try XCTUnwrap(PostcardExporter.image(layout: layout, content: content(art, code: true)))
            XCTAssertEqual(try decodedCodes(in: image), [PostmarkArt.downloadURL], "\(layout)")
        }
    }

    func testSavedPostcardsHaveNoCode() throws {
        let art = UIImage(cgImage: try street(width: 1200, height: 900))
        let image = try XCTUnwrap(PostcardExporter.image(layout: .scenic, content: content(art, code: false)))
        XCTAssertEqual(try decodedCodes(in: image), [])
    }

    func testDownloadCodeEncodesTheAppStorePage() throws {
        let code = try XCTUnwrap(PostmarkArt.downloadCode()?.cgImage)
        XCTAssertEqual(code.width, code.height)
        XCTAssertEqual(PostmarkArt.downloadURL, "https://apps.apple.com/app/id6837998741")
    }

    func testLineArtIsSquareAndTintable() throws {
        let lines = try XCTUnwrap(PostmarkArt.lineArt(from: street(), side: 120)?.cgImage)
        XCTAssertEqual(lines.width, 120)
        XCTAssertEqual(lines.height, 120)
        XCTAssertNotEqual(lines.alphaInfo, .none)
    }

    func testVerticalTextFlowsIntoColumnsWithVerticalPunctuation() {
        let columns = VerticalText.columns("天空亮了，寄给你。", size: 10, height: 54)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].count, 5)
        XCTAssertEqual(String(columns[0]), "天空亮了︐")
        XCTAssertEqual(columns[1].last, "︒")
    }

    func testNoColumnBeginsWithPunctuation() {
        let columns = VerticalText.columns("路口的灯是红色的，行人走过斑马线。我站在这，也像被照了一整天。", size: 12, height: 86)
        XCTAssertFalse(columns.contains { "︐︒".contains($0[0]) }, "\(columns.map { String($0) })")
        XCTAssertEqual(columns.joined().count, 31)
        XCTAssertTrue(columns.allSatisfy { $0.count <= 6 })
        XCTAssertEqual(VerticalText.columns("天空亮了「你好」", size: 10, height: 54).map { String($0) }, ["天空亮了", "﹁你好﹂"])
        XCTAssertEqual(VerticalText.columns("。。。。。。。", size: 10, height: 54).joined().count, 7)
    }

    func testColumnsDoNotSplitAWord() {
        // Field case: 叶子 was set as 叶 at the foot of one column and 子 at the head of the next.
        let text = "路边有棵树，枝干光秃，叶子都落尽了。你若在，也该站在这里看。"
        let words = ["路边", "有", "棵", "树", "，", "枝干", "光秃", "，", "叶子", "都", "落尽", "了", "。",
                     "你", "若", "在", "，", "也", "该", "站", "在", "这里", "看", "。"]
        var starts = Set<Int>(), offset = 0
        for word in words { starts.insert(offset); offset += word.count }
        let columns = VerticalText.columns(text, size: 12, height: 86, wordStarts: starts).map { String($0) }
        XCTAssertFalse(columns.contains { $0.hasSuffix("叶") }, "\(columns)")
        XCTAssertEqual(columns.joined().count, text.count)
        // With every character a word start the old breaking is kept.
        XCTAssertEqual(VerticalText.columns(text, size: 12, height: 86, wordStarts: Set(0 ..< text.count)).map { String($0) },
                       ["路边有棵树︐", "枝干光秃︐叶", "子都落尽了︒", "你若在︐也该", "站在这里看︒"])
    }

    func testAParagraphDoesNotEndInASingleCharacter() {
        func columns(_ text: String) -> [String] {
            VerticalText.columns(text, size: 12, height: 86, wordStarts: Set(0 ..< text.count)).map { String($0) }
        }
        XCTAssertEqual(columns("风从海上吹来了。"), ["风从海上吹", "来了︒"])
        XCTAssertEqual(columns("风从海上慢慢吹"), ["风从海上慢", "慢吹"])
        XCTAssertEqual(columns("风从海上慢慢吹\n好"), ["风从海上慢", "慢吹", "好"], "a line of its own stays")
        XCTAssertEqual(columns("风从海，上慢吹"), ["风从海︐上", "慢吹"])
        // A word comes along whole.
        let text = "风从海上慢慢吹"
        XCTAssertEqual(VerticalText.columns(text, size: 12, height: 86, wordStarts: [0, 1, 2, 4, 6]).map { String($0) },
                       ["风从海上", "慢慢吹"])
    }

    func testSystemTokenizerKeepsCommonWordsTogether() {
        let text = "路边有棵树，枝干光秃，叶子都落尽了。你若在，也该站在这里看。"
        let columns = VerticalText.columns(text, size: 12, height: 86).map { String($0) }
        XCTAssertFalse(columns.contains { $0.hasSuffix("叶") }, "\(columns)")
        XCTAssertFalse(columns.contains { "︐︒".contains($0.first!) }, "\(columns)")
    }

    func testLongVerticalMessageShrinksToStayInItsBox() {
        let message = String(repeating: "今天的天空特别蓝，寄给远方的你。", count: 4).prefix(60)
        let text = VerticalText(text: String(message), size: 12, width: 96, height: 86, color: .black)
        let size = text.fittedSize
        XCTAssertLessThan(size, 12)
        let used = CGFloat(VerticalText.columns(String(message), size: size, height: 86).count) * VerticalText.columnWidth(size)
        XCTAssertLessThanOrEqual(used, 96)
    }

    func testNumbersAreNotReusedAfterDeletingTheNewest() throws {
        let store = PostcardStore(directory: folder)
        _ = try store.add(art: street())
        let second = try store.add(art: street())
        store.delete(second)
        XCTAssertEqual(PostcardStore(directory: folder).nextSerial, 3)
        XCTAssertEqual(try store.add(art: street()).serial, 3)
    }

    func testDatesAndNumbersOnTheFronts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17, minute: 42))!
        XCTAssertEqual(PostcardFormat.dotted(date), "2026.12.12")
        XCTAssertEqual(PostcardFormat.monthDay(date), "12.12")
        XCTAssertEqual(PostcardFormat.clock(date), "17:42")
        XCTAssertEqual(PostcardFormat.chineseDay(date), "十二月十二日")
        XCTAssertEqual(PostcardFormat.englishDay(date), "12 Dec 2026")
        XCTAssertEqual(PostcardFormat.chineseNumber(31), "三十一")
        XCTAssertEqual(PostcardFormat.chineseNumber(20), "二十")
        XCTAssertEqual(PostcardFormat.serial(127, digits: 6), "000127")
    }

    func testSkyFollowsTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func at(_ hour: Int) -> SkyTime {
            SkyTime.at(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: hour))!, calendar: calendar)
        }
        XCTAssertEqual(at(6), .dawn)
        XCTAssertEqual(at(12), .day)
        XCTAssertEqual(at(17), .dusk)
        XCTAssertEqual(at(23), .night)
        XCTAssertEqual(at(2), .night)
    }

    func testDeletingTheOpenPostcardGoesBackToTheAlbum() throws {
        let store = PostcardStore(directory: folder)
        let model = AppModel(store: store, signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer())
        let card = try store.add(art: street())
        let other = try store.add(art: street())
        model.phase = .postcard(PostcardDraft(card: card, art: UIImage(cgImage: try street()), lineArt: nil))
        model.delete(other)
        XCTAssertNotEqual(model.phase, .home)
        model.delete(card)
        XCTAssertEqual(model.phase, .home)
        XCTAssertTrue(store.cards.isEmpty)
    }

    func testAppOpensOnTheAlbum() {
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer())
        XCTAssertEqual(model.phase, .home)
        model.openCamera()
        XCTAssertEqual(model.phase, .camera)
        model.goHome()
        XCTAssertEqual(model.phase, .home)
    }

    func testRemovedCardsComeBackOnUndoAndGoForGoodOtherwise() throws {
        let store = PostcardStore(directory: folder)
        let first = try store.add(art: street())
        let second = try store.add(art: street())
        let third = try store.add(art: street())
        let removed = store.remove([first, third])
        XCTAssertEqual(store.cards.map(\.id), [second.id])
        XCTAssertNil(store.art(for: first))
        store.restore(removed)
        XCTAssertEqual(store.cards.map(\.id), [third.id, second.id, first.id])
        XCTAssertNotNil(store.art(for: first))

        store.purge(store.remove([second]))
        XCTAssertEqual(PostcardStore(directory: folder).cards.map(\.id), [third.id, first.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(second.artFile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Trash/" + second.artFile).path))
    }

    func testUndoInTheModelPutsTheCardBack() throws {
        let store = PostcardStore(directory: folder)
        let model = AppModel(store: store, signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer())
        let card = try store.add(art: street())
        model.remove([card])
        XCTAssertTrue(store.cards.isEmpty)
        XCTAssertEqual(model.pendingUndo?.removed.cards.map(\.id), [card.id])
        model.undoRemove()
        XCTAssertEqual(store.cards.map(\.id), [card.id])
        XCTAssertNil(model.pendingUndo)
    }

    func testCardsSavedBeforePlacesStillLoad() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let art = try XCTUnwrap(UIImage(cgImage: try street()).jpegData(compressionQuality: 0.9))
        try art.write(to: folder.appendingPathComponent("old.jpg"))
        let json = """
        {"lastSerial":4,"cards":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","serial":4,"created":"2026-12-13T09:00:00Z",
        "layout":"ticket","message":"旧的","place":"","showsSignature":true,"showsDate":true,"artFile":"old.jpg"}]}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("postcards.json"))
        let store = PostcardStore(directory: folder)
        let card = try XCTUnwrap(store.cards.first)
        XCTAssertNil(card.location)
        XCTAssertNil(card.placeSource)
        XCTAssertFalse(card.awaitsPlaceName)
        XCTAssertEqual(store.nextSerial, 5)
    }

    func testOnlyUnnamedCardsWithAPositionWaitForAName() throws {
        let store = PostcardStore(directory: folder)
        var card = try store.add(art: street(), location: GeoPoint(latitude: 31.21, longitude: 121.44))
        XCTAssertTrue(card.awaitsPlaceName)
        card.place = "武康路"
        card.placeSource = .auto
        XCTAssertTrue(card.awaitsPlaceName, "a short name from an older version is looked up again")
        card.placeDetailed = true
        XCTAssertFalse(card.awaitsPlaceName)
        card.placeDetailed = nil
        card.placeSource = .manual
        XCTAssertFalse(card.awaitsPlaceName, "what the person wrote stays")
        card.place = ""
        card.placeSource = .manual
        XCTAssertFalse(card.awaitsPlaceName, "a name cleared by hand stays empty")
        XCTAssertEqual(PostcardStore(directory: folder).cards.first?.location, GeoPoint(latitude: 31.21, longitude: 121.44))
    }

    func testAPlaceNameTheAppFilledInNeverAsksForAMapUpdate() throws {
        let store = PostcardStore(directory: folder)
        var card = try store.add(art: street(), location: GeoPoint(latitude: 35.7, longitude: 139.56))
        card.place = "中町"
        card.placeSource = .auto
        let stamp = card.mapStamp
        card.place = "武蔵野市 中町1丁目"
        XCTAssertFalse(card.differs(fromMapStamp: stamp), "the app looked the name up again")
        card.placeSource = .manual
        XCTAssertTrue(card.differs(fromMapStamp: stamp), "the person wrote another place")
        card.placeSource = .auto
        card.message = "雨停了"
        XCTAssertTrue(card.differs(fromMapStamp: stamp), "the person wrote other words")
    }

    func testPlaceNamesSayCityDistrictAndStreetButNeverTheHouse() {
        func name(_ name: String?, _ street: String?, _ district: String?, _ city: String?, _ region: String? = nil) -> String? {
            PlaceFinder.detailedName(name: name, thoroughfare: street, subLocality: district, locality: city, administrativeArea: region)
        }
        XCTAssertEqual(name("武康路390号", "武康路", "徐汇区", "上海市", "上海市"), "上海市 徐汇区 武康路")
        XCTAssertEqual(name("中町1丁目5-3", "中町1丁目", "中町", "世田谷区", "東京都"), "世田谷区 中町1丁目")
        XCTAssertEqual(name("中町", "中町1丁目", "中町", "武蔵野市", "東京都"), "武蔵野市 中町1丁目")
        XCTAssertEqual(name("東京都世田谷区中町1丁目5-3", nil, "中町", "世田谷区", "東京都"), "世田谷区 中町1丁目")
        XCTAssertEqual(name("中町", nil, "中町", "世田谷区", "東京都"), "世田谷区 中町")
        XCTAssertEqual(name("等々力渓谷公園", "等々力1丁目", "等々力", "世田谷区", "東京都"), "世田谷区 等々力渓谷公園")
        XCTAssertEqual(name("上海市", nil, "徐汇区", "上海市"), "上海市 徐汇区")
        XCTAssertEqual(PlaceFinder.detailedName(name: "延安东路", thoroughfare: "延安东路", subLocality: nil, locality: "上海",
                                                county: "黄浦区", administrativeArea: "上海市"), "上海 黄浦区 延安东路")
        XCTAssertEqual(name("12 Rue de Rivoli", "Rue de Rivoli", "Le Marais", "Paris", "Île-de-France"), "Rue de Rivoli, Paris")
        XCTAssertEqual(name("Ebisu Bridge", "Dotonbori", "Chuo", "Osaka"), "Ebisu Bridge, Osaka")
        XCTAssertEqual(name(nil, " ", nil, "Kyoto"), "Kyoto")
        XCTAssertNil(name(nil, nil, nil, nil))
    }

    func testOnlyNetworkTroubleStopsNamingTheOtherCards() {
        XCTAssertEqual(PlaceFinder.lookup(for: CLError(.geocodeFoundNoResult)), .nothingThere)
        XCTAssertEqual(PlaceFinder.lookup(for: CLError(.network)), .unreachable)
        XCTAssertEqual(PlaceFinder.lookup(for: URLError(.notConnectedToInternet)), .unreachable)
    }

    func testImportedPhotosKeepTheirGPSPosition() throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 35.0116, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 135.7681, kCGImagePropertyGPSLongitudeRef: "E"]
        CGImageDestinationAddImage(destination, try street(), [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let point = try XCTUnwrap(PlaceFinder.location(inPhoto: data as Data))
        XCTAssertEqual(point.latitude, 35.0116, accuracy: 1e-4)
        XCTAssertEqual(point.longitude, 135.7681, accuracy: 1e-4)
        let plain = try XCTUnwrap(UIImage(cgImage: try street()).jpegData(compressionQuality: 0.9))
        XCTAssertNil(PlaceFinder.location(inPhoto: plain))
    }

    func testAlbumGroupsByMonthAndPlace() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func card(_ serial: Int, _ month: Int, _ day: Int, _ hour: Int, place: String = "") -> Postcard {
            var value = Postcard(serial: serial, created: calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!,
                                 artFile: "\(serial).jpg")
            value.place = place
            return value
        }
        let cards = [card(1, 11, 2, 12, place: "西湖"), card(2, 11, 20, 22, place: "武康路"), card(3, 12, 1, 6),
                     card(4, 12, 14, 21, place: "武康路"), card(5, 12, 13, 10, place: "西湖 ")]
        let months = AlbumIndex.months(cards, calendar: calendar)
        XCTAssertEqual(months.map(\.id), [202612, 202611])
        XCTAssertEqual(months[0].cards.map(\.serial), [4, 5, 3])
        XCTAssertEqual(months[1].cards.map(\.serial), [2, 1])

        let places = AlbumIndex.places(cards)
        XCTAssertEqual(places.map(\.name), ["武康路", "西湖", nil])
        XCTAssertEqual(places[1].cards.map(\.serial), [5, 1])
        XCTAssertEqual(AlbumIndex.placeCount(cards), 2)

        var filter = AlbumFilter()
        filter.sky = .night
        XCTAssertEqual(cards.filter { filter.matches($0, calendar: calendar) }.map(\.serial), [2, 4])
        filter = AlbumFilter(query: "武康")
        XCTAssertEqual(cards.filter { filter.matches($0, calendar: calendar) }.map(\.serial), [2, 4])
        var written = cards[2]
        written.message = "早上好"
        filter = AlbumFilter(writtenOnly: true)
        XCTAssertTrue(filter.matches(written))
        XCTAssertFalse(filter.matches(cards[0]))
    }

    func testSamplePostcardsShipWithSharpPictures() throws {
        XCTAssertEqual(SamplePostcard.all.count, 6)
        XCTAssertEqual(Set(SamplePostcard.all.map(\.layout)).count, 6, "each sample shows a different layout")
        for sample in SamplePostcard.all {
            let art = try XCTUnwrap(sample.art, sample.id)
            XCTAssertGreaterThanOrEqual(art.size.width, 1536, sample.id)
        }
    }

    // MARK: Nothing gets lost

    func testADamagedListOfCardsIsReadFromItsBackupOrRebuilt() throws {
        let store = PostcardStore(directory: folder)
        var first = try store.add(art: street())
        first.message = "路灯亮了"
        store.update(first)
        _ = try store.add(art: street())
        let index = folder.appendingPathComponent("postcards.json")
        try Data("{ broken".utf8).write(to: index)
        // The backup is one change behind: the newest card comes back from its picture.
        let again = PostcardStore(directory: folder)
        XCTAssertEqual(again.cards.count, 2)
        XCTAssertTrue(again.cards.contains { $0.message == "路灯亮了" })

        try Data("{ broken".utf8).write(to: index)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("postcards.backup.json"))
        let rebuilt = PostcardStore(directory: folder)
        XCTAssertEqual(rebuilt.cards.count, 2, "every picture is still a card")
        XCTAssertEqual(PostcardStore(directory: folder).cards.count, 2)
    }

    func testOneUnreadableCardDoesNotTakeTheOthers() throws {
        let store = PostcardStore(directory: folder)
        let kept = try store.add(art: street())
        let bad = try store.add(art: street())
        let index = folder.appendingPathComponent("postcards.json")
        let text = try String(contentsOf: index, encoding: .utf8)
            .replacingOccurrences(of: "\"serial\":\(bad.serial)", with: "\"serial\":\"?\"")
        try Data(text.utf8).write(to: index)
        let again = PostcardStore(directory: folder)
        XCTAssertTrue(again.cards.contains { $0.id == kept.id })
        XCTAssertTrue(again.cards.contains { $0.artFile == bad.artFile }, "its picture becomes a card again")
    }

    func testAnImportedPhotoKeepsItsOwnDate() throws {
        let store = PostcardStore(directory: folder)
        let today = try store.add(art: street())
        let old = try store.add(art: street(), date: Date(timeIntervalSinceNow: -400 * 86_400))
        XCTAssertEqual(store.cards.map(\.id), [today.id, old.id])
        XCTAssertEqual(store.latest?.id, old.id, "still the one made last")
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertEqual(PlaceFinder.date(fromEXIF: "2024:05:01 09:30:00", timeZone: zone)?.timeIntervalSince1970, 1_714_523_400)
        XCTAssertNil(PlaceFinder.date(fromEXIF: "0000:00:00 00:00:00", timeZone: zone))
        XCTAssertNil(PlaceFinder.date(fromEXIF: "2999:05:01 09:30:00", timeZone: zone))
    }

    func testPendingShotsSurviveUntilTheyAreDrawn() throws {
        let shots = PendingShots(directory: folder.appendingPathComponent("Pending"))
        let shot = PendingShot(created: Date(timeIntervalSince1970: 1_800_000_000), location: GeoPoint(latitude: 35, longitude: 135))
        try shots.keep(shot, photo: street(), original: Data([1, 2, 3]))
        XCTAssertEqual(shots.all(), [shot])
        XCTAssertNotNil(shots.photo(of: shot))
        XCTAssertEqual(shots.best(of: shot), Data([1, 2, 3]))
        shots.remove(shot)
        XCTAssertTrue(shots.all().isEmpty)
    }

    func testTheLargeModelFallsBackAndIsGivenUpAfterTwoFailures() async throws {
        struct Broken: AnimeRendering {
            let identifier = "broken"
            func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
                throw CocoaError(.featureUnsupported)
            }
        }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let trial = TurboGuard(version: 3, defaults: defaults)
        let renderer = FallbackRenderer(primary: Broken(), backup: EchoRenderer(), trial: trial)
        _ = try await renderer.render(street()) { _ in }
        XCTAssertFalse(trial.isDisabled)
        _ = try await renderer.render(street()) { _ in }
        XCTAssertTrue(trial.isDisabled)
        XCTAssertFalse(TurboGuard(version: 4, defaults: defaults).isDisabled, "a newer version gets its own chance")
        // Closed in the middle of a drawing on screen: given up at the next launch.
        TurboGuard(version: 4, defaults: defaults).begin()
        XCTAssertTrue(TurboGuard(version: 4, defaults: defaults).isDisabled)
    }

    func testACityPostcardHidesTheStreetOnThePictureToo() throws {
        let store = PostcardStore(directory: folder)
        var card = try store.add(art: street(), location: GeoPoint(latitude: 31.21, longitude: 121.44))
        card.place = "武康路"
        let model = AppModel(store: store, signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer(), messageWriter: nil)
        let draft = PostcardDraft(card: card, art: UIImage(cgImage: try street()), lineArt: nil)
        XCTAssertEqual(MapPublishing.content(draft: draft, precision: .block, city: nil, model: model).place, "武康路")
        XCTAssertEqual(MapPublishing.content(draft: draft, precision: .city, city: "上海市", model: model).place, "上海市")
        XCTAssertEqual(MapPublishing.content(draft: draft, precision: .city, city: nil, model: model).place, "")
    }

    func testPostmarkSunRunsAroundA24HourDial() {
        XCTAssertEqual(BrandPostmark.angle(hour: 12), -.pi / 2, accuracy: 1e-9)
        XCTAssertEqual(BrandPostmark.angle(hour: 18), 0, accuracy: 1e-9)
        XCTAssertEqual(BrandPostmark.angle(hour: 0), -.pi * 1.5, accuracy: 1e-9)
    }

    func testBundledStudentModelIsPreferred() {
        let student = BundledStudentRenderer()
        XCTAssertNotNil(student)
        XCTAssertNotNil(student?.sharpenURL, "AnimeSharpen should ship next to the student")
        XCTAssertEqual(AnimeRenderers.preferred.identifier, "bundled-student")
        let size = BundledStudentRenderer.workingSize(width: 1280, height: 960)
        XCTAssertEqual(size.width, 1024)
        XCTAssertEqual(size.height, 768)
        XCTAssertEqual(BundledStudentRenderer.workingSize(width: 100, height: 80).width, 256)
        let out = BundledStudentRenderer.outputSize(width: 1280, height: 960)
        XCTAssertEqual(out.width, 2400)
        XCTAssertEqual(out.height, 1800)
    }

    func testDarkLiftMatchesTheTrainingNumbers() throws {
        XCTAssertEqual(DarkLift.gamma(forMeanLuma: 0.5), 1)
        XCTAssertEqual(DarkLift.gamma(forMeanLuma: 0.1), log(0.28) / log(0.1), accuracy: 1e-9)
        XCTAssertEqual(DarkLift.gamma(forMeanLuma: 0.001), 0.45)
        let dark = try solid(gray: 20, width: 80, height: 60)
        XCTAssertLessThan(DarkLift.meanLuma(dark), 0.1)
        let lifted = try XCTUnwrap(DarkLift.prepared(dark, width: 80, height: 60))
        XCTAssertGreaterThan(DarkLift.meanLuma(lifted), 0.2)
        let bright = try solid(gray: 160, width: 80, height: 60)
        let kept = try XCTUnwrap(DarkLift.prepared(bright, width: 80, height: 60))
        XCTAssertEqual(DarkLift.meanLuma(kept), DarkLift.meanLuma(bright), accuracy: 0.01)
    }

    func testTopPadMirrorsTheTopRows() throws {
        let photo = try solid(gray: 160, width: 32, height: 40)
        let padded = try XCTUnwrap(DarkLift.prepared(photo, width: 32, height: 40, topPad: 16))
        XCTAssertEqual(padded.width, 32)
        XCTAssertEqual(padded.height, 56)
        XCTAssertEqual(DarkLift.meanLuma(padded), DarkLift.meanLuma(photo), accuracy: 0.01)
    }

    func testStudentDrawsAtPostcardSize() async throws {
        let student = try XCTUnwrap(BundledStudentRenderer())
        let art = try await student.render(try street(), progress: { _ in })
        XCTAssertEqual(max(art.width, art.height), 2400)
    }

    private func solid(gray: UInt8, width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let v = CGFloat(gray) / 255
        context.setFillColor(CGColor(colorSpace: space, components: [v, v, v, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testDevelopingSavesACheckInAndOpensItsPostcards() async throws {
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer())
        model.develop(try street())
        for _ in 0 ..< 200 {
            if case .postcard = model.phase { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .postcard(let draft) = model.phase else { return XCTFail("Still \(model.phase)") }
        XCTAssertEqual(model.store.cards.count, 1)
        XCTAssertEqual(draft.card.serial, 1)
        XCTAssertNotNil(draft.lineArt)
    }

    /// Answers only when it is told to, like Vision on a phone that is slow to start it.
    private final class SlowFinder: @unchecked Sendable {
        private let gate = DispatchSemaphore(value: 0)
        let answer = FocusPoint(x: 0.2, y: 0.8)
        func find() -> FocusPoint? { gate.wait(); return answer }
        func finish() { gate.signal() }
    }

    private struct SlowWriter: MessageWriting {
        let gate: DispatchSemaphore
        func message(for photo: CGImage) -> String? { gate.wait(); return "慢慢写好的一句话。" }
    }

    private func slowModel(_ finder: SlowFinder, writer: SlowWriter?) -> AppModel {
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer(), messageWriter: writer)
        model.subjectFinder = { _ in finder.find() }
        model.faceFinder = { _ in [] }
        return model
    }

    /// Up to a minute: on a busy Mac opening took 13 seconds once and more than 20 the next time.
    private func opened(_ model: AppModel) async throws -> PostcardDraft? {
        for _ in 0 ..< 600 {
            if case .postcard(let draft) = model.phase { return draft }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0 ..< 600 where !ready() { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testAPostcardIsSavedAndOpensBeforeItsSubjectAndWordsAreFound() async throws {
        let finder = SlowFinder(), gate = DispatchSemaphore(value: 0)
        let model = slowModel(finder, writer: SlowWriter(gate: gate))
        model.develop(try street())
        // Neither has answered, and neither will until it is told to.
        let first = try await opened(model)
        let draft = try XCTUnwrap(first, "the postcard waited for them")
        XCTAssertNil(draft.card.focus)
        XCTAssertEqual(draft.card.message, "")
        XCTAssertEqual(PostcardStore(directory: folder).cards.map(\.id), [draft.card.id], "it is on disk already")
        XCTAssertTrue(PendingShots(directory: folder.appendingPathComponent("Pending")).all().isEmpty)

        finder.finish()
        gate.signal()
        try await wait { model.store.cards.first?.focus != nil && model.store.cards.first?.message != "" }
        let card = try XCTUnwrap(model.store.cards.first)
        XCTAssertEqual(card.focus, finder.answer)
        XCTAssertEqual(card.suggestedFocus, finder.answer)
        XCTAssertEqual(card.message, "慢慢写好的一句话。")
        XCTAssertEqual(card.messageSource, .auto)
        guard case .postcard(let shown) = model.phase else { return XCTFail("the open postcard closed") }
        XCTAssertEqual(shown.card, card, "the open postcard shows it too")
        XCTAssertEqual(PostcardStore(directory: folder).cards.first?.focus, finder.answer)
    }

    func testALateSubjectLeavesWhatThePersonChose() async throws {
        let finder = SlowFinder(), gate = DispatchSemaphore(value: 0)
        let model = slowModel(finder, writer: SlowWriter(gate: gate))
        model.develop(try street())
        let first = try await opened(model)
        var card = try XCTUnwrap(first).card
        card.focus = .middle
        card.message = "我自己写的"
        card.messageSource = .manual
        model.update(card)
        finder.finish()
        gate.signal()
        try await wait { model.store.cards.first?.suggestedFocus != nil }
        // Room for the words to arrive as well.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.store.cards.first?.suggestedFocus, finder.answer, "AI 推荐 still offers it")
        XCTAssertEqual(model.store.cards.first?.focus, .middle)
        XCTAssertEqual(model.store.cards.first?.message, "我自己写的")
    }

    func testACardBeingSharedIsNotChangedByALateSubject() async throws {
        let finder = SlowFinder()
        let model = slowModel(finder, writer: nil)
        model.develop(try street())
        let first = try await opened(model)
        let card = try XCTUnwrap(first).card
        model.settle(card)
        finder.finish()
        try await wait { model.store.cards.first?.suggestedFocus != nil }
        XCTAssertNotNil(model.store.cards.first?.suggestedFocus)
        XCTAssertNil(model.store.cards.first?.focus)
        XCTAssertEqual(model.store.cards.first?.mapStamp, card.mapStamp, "the copy on the map is still up to date")
    }

    func testTheFacesOfAPostcardAreKeptWithoutMakingItsMapCopyOld() async throws {
        let finder = SlowFinder()
        finder.finish()
        let model = slowModel(finder, writer: nil)
        let face = FaceBox(vision: CGRect(x: 0.5, y: 0.6, width: 0.1, height: 0.1))
        model.faceFinder = { _ in [face] }
        model.develop(try street())
        let first = try await opened(model)
        let id = try XCTUnwrap(first).card.id
        try await wait { model.store.cards.first?.faces != nil && model.store.cards.first?.focus != nil }
        var card = try XCTUnwrap(model.store.cards.first)
        XCTAssertEqual(card.faces, [face])
        // The fronts go by the faces and the subject until the person chooses.
        XCTAssertNil(card.chosenFocus)
        XCTAssertEqual(card.scene.faces, [face.rect])
        XCTAssertEqual(card.scene.subject, finder.answer.point)
        var moved = card
        moved.focus = .middle
        XCTAssertEqual(model.content(for: moved, art: UIImage(cgImage: try street())).focus, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(face.y, 0.3, accuracy: 0.001)
        XCTAssertEqual(PostcardStore(directory: folder).cards.first?.faces, [face])
        let stamp = card.mapStamp
        // A card from an older version gets them when it is opened.
        card.faces = nil
        model.update(card)
        XCTAssertEqual(card.mapStamp, stamp)
        await model.findFaces(for: card, art: UIImage(cgImage: try street()))
        XCTAssertEqual(model.store.cards.first(where: { $0.id == id })?.faces, [face])
    }

    func testNewPostcardGetsTheWrittenDefaultMessage() async throws {
        struct FixedWriter: MessageWriting {
            func message(for photo: CGImage) -> String? { "雨停了，石板路还湿着。我慢慢走，把这一段路寄给你。" }
        }
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: EchoRenderer(), messageWriter: FixedWriter())
        model.develop(try street())
        for _ in 0 ..< 200 {
            if case .postcard = model.phase { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .postcard(let draft) = model.phase else { return XCTFail("Still \(model.phase)") }
        XCTAssertEqual(draft.card.message, "雨停了，石板路还湿着。我慢慢走，把这一段路寄给你。")
        XCTAssertEqual(model.store.cards.first?.message, draft.card.message, "the default is saved, so the user edits it")
        XCTAssertEqual(draft.card.messageSource, .auto, "the app's own words don't count as the person's")
        XCTAssertFalse(AlbumFilter(writtenOnly: true).matches(draft.card))
    }

    func testAFailedDrawingKeepsThePhotoAndGoesBackWhereItStarted() async throws {
        struct Failing: AnimeRendering {
            let identifier = "failing"
            func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
                throw CocoaError(.featureUnsupported)
            }
        }
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             renderer: Failing(), messageWriter: nil)
        XCTAssertEqual(model.phase, .home)
        model.develop(try street(), original: Data([7]))
        for _ in 0 ..< 100 where model.failedShot == nil { try await Task.sleep(for: .milliseconds(50)) }
        let shot = try XCTUnwrap(model.failedShot)
        let shots = PendingShots(directory: folder.appendingPathComponent("Pending"))
        XCTAssertEqual(shots.all().map(\.id), [shot.id], "the photo is safe on disk")
        // Drawn again with a renderer that works, it becomes a card and the waiting photo goes.
        model.renderer = EchoRenderer()
        model.redraw(shot)
        for _ in 0 ..< 200 {
            if case .postcard = model.phase { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.store.cards.count, 1)
        XCTAssertNotNil(model.store.cards.first?.photoFile)
        XCTAssertTrue(shots.all().isEmpty)

        model.goHome()
        model.renderer = Failing()
        model.develop(try street())
        for _ in 0 ..< 100 where model.failedShot == nil { try await Task.sleep(for: .milliseconds(50)) }
        model.cancelDeveloping()
        XCTAssertEqual(model.phase, .home, "an import from the album returns to the album, not the camera")
        XCTAssertTrue(shots.all().isEmpty, "不要了 lets the photo go")
        XCTAssertEqual(model.store.cards.count, 1)
    }

    func testCleanDraftsHaveNoWornPhraseInventedActionOrRepeat() {
        XCTAssertTrue(MessageSampler.isClean("花开得正盛，颜色浓得像要滴下来。春天走得慢，你那里也慢些。"))
        XCTAssertFalse(MessageSampler.isClean("花开得正盛，颜色浓得像要滴下来。我站在这里，想起你总爱看花。"))
        XCTAssertFalse(MessageSampler.isClean("绿茎斜伸，像刚栽好的样子。我摸了摸它们，它不动。"))
        XCTAssertFalse(MessageSampler.isClean("风很轻，吹过河面。风很轻，我也很轻。"))
        XCTAssertTrue(MessageSampler.isClean("一盏，一盏，路灯亮了。街上的人走得很慢。"), "a word may be said twice")
    }

    func testGuidanceFavoursWhatThePhotoShowsAndRulesOutTheUnlikely() {
        // Characters 0 and 1 are equally likely for the photo; 1 is what the model writes for any photo.
        let photo: [Float] = [2, 2, 0, -8], blank: [Float] = [0, 3, 0, 0]
        let guided = MessageSampler.guided(photo, blank: blank, strength: 0.5, plausibility: 0.1)
        XCTAssertGreaterThan(guided[0], guided[1])
        XCTAssertEqual(guided[3], -.infinity, "far less likely than the best: ruled out")
        XCTAssertTrue(guided[2].isFinite)
        XCTAssertEqual(MessageSampler.guided(photo, blank: blank, strength: 0, plausibility: 0.1), photo, "off")
        XCTAssertNotNil(MessageWriter.grey())
    }

    func testMessageModelLanguages() {
        XCTAssertEqual(MessageWriter.chineseScript("zh-Hans"), .simplified)
        XCTAssertEqual(MessageWriter.chineseScript("zh-Hant"), .traditional)
        XCTAssertEqual(MessageWriter.chineseScript("zh-HK"), .traditional)
        XCTAssertNil(MessageWriter.chineseScript("en"))
        XCTAssertNil(MessageWriter.chineseScript("ja"))
    }

    /// Runs only once the trained model is bundled (App/Resources/MessageEncoder.mlpackage etc.).
    func testBundledMessageModelWritesAShortChineseMessage() throws {
        let writer = MessageWriter(traditional: false, bundle: Bundle(for: AppModel.self))
        try XCTSkipUnless(writer.isAvailable, "No message model bundled yet")
        let text = try XCTUnwrap(writer.message(for: try street(width: 800, height: 600), seed: 7))
        XCTAssert((MessageSampler.minCharacters ... MessageSampler.maxCharacters).contains(text.count), text)
        XCTAssert(MessageSampler.sentenceEnds.contains(try XCTUnwrap(text.last)), text)
        let traditional = MessageWriter(traditional: true, bundle: Bundle(for: AppModel.self))
        XCTAssertNotNil(traditional.message(for: try street(width: 800, height: 600), seed: 7))
    }

    func testAPhotoOfPeopleGetsWordsAboutThePlaceAndEachRewriteDiffers() throws {
        let photo = try street(width: 800, height: 600)
        let writer = MessageWriter(traditional: false, bundle: Bundle(for: AppModel.self))
        writer.isOfPeople = { _ in true }
        writer.setting = { _ in .night }
        let allowed = Set(PlaceWords.lines(for: .night) + PlaceWords.lines(for: .anywhere))
        var last: String?
        for _ in 0 ..< 30 {
            let text = try XCTUnwrap(writer.message(for: photo))
            XCTAssertTrue(allowed.contains(text), text)
            XCTAssertNotEqual(text, last)
            last = text
        }
        let traditional = MessageWriter(traditional: true, bundle: Bundle(for: AppModel.self))
        traditional.isOfPeople = writer.isOfPeople
        traditional.setting = writer.setting
        XCTAssertFalse(allowed.contains(try XCTUnwrap(traditional.message(for: photo))), "converted")
    }

    func testOnlyMessagesThePersonWroteCountAsWritten() throws {
        let store = PostcardStore(directory: folder)
        var auto = try store.add(art: street())
        auto.message = "路灯一盏盏亮了，想起你说过的那条街。"
        auto.messageSource = .auto
        var own = auto
        own.messageSource = .manual
        var older = auto
        older.messageSource = nil // saved before the source was kept: counts as the person's own
        let filter = AlbumFilter(writtenOnly: true)
        XCTAssertFalse(filter.matches(auto))
        XCTAssertTrue(filter.matches(own))
        XCTAssertTrue(filter.matches(older))
        XCTAssertTrue(AlbumFilter(query: "路灯").matches(auto), "search still finds what is printed on the card")
    }

    func testPicturesNoCardPointsToAreClearedOnLaunch() throws {
        let store = PostcardStore(directory: folder)
        let card = try store.add(art: street())
        let stray = folder.appendingPathComponent("stray.jpg")
        try Data([0xFF, 0xD8]).write(to: stray)
        let reopened = PostcardStore(directory: folder)
        XCTAssertEqual(reopened.cards.map(\.id), [card.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(card.artFile).path))
    }

    func testRemovingTheOpenCardCanGoBackToTheCamera() throws {
        let store = PostcardStore(directory: folder)
        let model = AppModel(store: store, signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                                                    directory: folder), messageWriter: nil)
        let card = try store.add(art: street())
        model.phase = .postcard(PostcardDraft(card: card, art: UIImage(cgImage: try street()), lineArt: nil))
        model.remove([card], leavingTo: .camera)
        XCTAssertEqual(model.phase, .camera)
        XCTAssertNotNil(model.pendingUndo)
        model.undoRemove()
        XCTAssertEqual(store.cards.map(\.id), [card.id])
    }

    func testPictureWindowKeepsTheChosenPartWithoutGaps() {
        // A 3:4 portrait picture in a wide window: 300 x 400 shown, 132 high window.
        let shown = FilledImage.filledSize(of: CGSize(width: 768, height: 1024), in: CGSize(width: 300, height: 132))
        XCTAssertEqual(shown.width, 300, accuracy: 0.01)
        XCTAssertEqual(shown.height, 400, accuracy: 0.01)
        XCTAssertEqual(FilledImage.edge(0.5, shown: 400, box: 132), -134, accuracy: 0.01, "middle")
        XCTAssertEqual(FilledImage.edge(0, shown: 400, box: 132), 0, accuracy: 0.01, "top, never a gap above")
        XCTAssertEqual(FilledImage.edge(1, shown: 400, box: 132), -268, accuracy: 0.01, "bottom, never a gap below")
        XCTAssertEqual(FilledImage.edge(0.3, shown: 300, box: 300), 0, accuracy: 0.01, "nothing to move across")
        XCTAssertEqual(FocusPoint(x: -1, y: 2), FocusPoint(x: 0, y: 1))
    }

    func testCardsSavedBeforeFocusOpenInTheMiddle() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","serial":3,"created":"2026-12-10T08:00:00Z","layout":"margin","message":"","place":"","showsSignature":true,"showsDate":true,"artFile":"a.jpg"}"#
        let card = try JSONDecoder.postcards.decode(Postcard.self, from: Data(json.utf8))
        XCTAssertNil(card.focus)
        XCTAssertNil(card.messageSource)
        let model = AppModel(store: PostcardStore(directory: folder),
                             signature: SignatureStore(defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: folder),
                             messageWriter: nil)
        let content = model.content(for: card, art: UIImage(cgImage: try street()))
        for layout in PostcardLayout.allCases { XCTAssertEqual(content.focus(in: layout.window), CGPoint(x: 0.5, y: 0.5)) }
    }
}
#endif
