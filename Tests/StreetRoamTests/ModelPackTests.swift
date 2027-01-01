#if os(iOS) && DEBUG
import CoreML
import XCTest
@testable import StreetRoam

/// Installs small stand-ins for the one-step drawer (ci/models/make_stand_ins.py) with the app's own code and draws
/// with them: a scene comes back as it is, a portrait as its negative. They have the inputs and outputs of the real
/// models, so every kind of model that may come later over the air is tried here before the app is released.
final class ModelPackTests: XCTestCase {
    private var root: URL!
    private let grey = 200

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("packs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        LoadedModels.releaseAll()
        try? FileManager.default.removeItem(at: root)
    }

    private func fixture(_ name: String) -> URL {
        // The simulator can read the repository.
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/models/\(name).mlpackage")
    }

    @discardableResult
    private func install(_ name: String, as spec: ModelPack = ModelCatalog.animeTurbo, version: Int = 4, interface: Int,
                         params: [String: Double], in library: ModelLibrary) async throws -> ModelManifest.Pack {
        let staging = root.appendingPathComponent(".download-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture(name), to: staging.appendingPathComponent(spec.items[0].file))
        let pack = ModelManifest.Pack(id: spec.id, version: version, interface: interface, params: params,
                                      files: [.init(path: spec.items[0].file + "/Manifest.json", url: "", size: 24_000, sha256: "")])
        try await library.install(pack, from: staging)
        return pack
    }

    /// Draws a plain grey photo with a face in its middle; returns the red of the face and of a corner.
    private func draw(with library: ModelLibrary, face: CGRect = CGRect(x: 0.35, y: 0.4, width: 0.3, height: 0.3)) async throws -> (face: Int, corner: Int) {
        var renderer = try XCTUnwrap(TurboRenderer(library: library, memory: 8 << 30))
        renderer.faces = { _ in [face] }
        let pixels = [UInt8](repeating: UInt8(grey), count: 1024 * 768 * 4)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let photo = try XCTUnwrap(CGImage(width: 1024, height: 768, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4096,
                                          space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let drawn = try await renderer.render(photo, progress: { _ in })
        XCTAssertEqual(max(drawn.width, drawn.height), BundledStudentRenderer.outputLongEdge)
        let small = try XCTUnwrap(DarkLift.rgba(drawn, width: 100, height: 75))
        func red(_ x: Int, _ y: Int) -> Int { Int(small[(y * 100 + x) * 4]) }
        return (red(50, 34), red(4, 4))
    }

    func testAOneFunctionDrawerInstallsAndDrawsScenesAndPortraits() async throws {
        let library = ModelLibrary(root: root)
        try await install("one-function", interface: 3, params: ["portrait": 1], in: library)
        XCTAssertEqual(library.installedModels.packs["animeturbo"]?.version, 4)
        let drawn = try await draw(with: library)
        XCTAssertEqual(drawn.corner, grey, accuracy: 12, "the scene")
        XCTAssertEqual(drawn.face, 255 - grey, accuracy: 25, "the portrait")
        // A smaller face goes onto the finished picture at the size it was drawn at.
        let further = try await draw(with: library, face: CGRect(x: 0.45, y: 0.46, width: 0.1, height: 0.13))
        XCTAssertEqual(further.corner, grey, accuracy: 12)
        XCTAssertEqual(further.face, 255 - grey, accuracy: 25, "the portrait further away")
        // Found again after the app was closed.
        XCTAssertNotNil(TurboRenderer(library: ModelLibrary(root: root), memory: 8 << 30))
    }

    func testADrawerWithTwoFunctionsStillWorks() async throws {
        let library = ModelLibrary(root: root)
        try await install("two-functions", interface: 2, params: ["portrait": 1, "sharpen": 0], in: library)
        XCTAssertNil(library.params("animeturbo")[PortraitPass.failed])
        let drawn = try await draw(with: library)
        XCTAssertEqual(drawn.corner, grey, accuracy: 12)
        XCTAssertEqual(drawn.face, 255 - grey, accuracy: 25)
    }

    func testAModelWithAnotherTileSizeAndOtherChipsDraws() async throws {
        let library = ModelLibrary(root: root)
        try await install("small-tile", interface: 3,
                          params: ["portrait": 1, "overlap": 32, "longSide": 768, "chips": 1, "minimumMemoryGB": 5, "sharpen": 0], in: library)
        XCTAssertEqual(library.params("animeturbo")[ModelLibrary.foundUnits], 1, "processor and graphics chip only")
        XCTAssertNotNil(TurboRenderer(library: library, memory: 6 << 30), "a smaller model for iPhones with 6 GB")
        let drawn = try await draw(with: library)
        XCTAssertEqual(drawn.corner, grey, accuracy: 12)
        XCTAssertEqual(drawn.face, 255 - grey, accuracy: 25)
    }

    func testFacesCanComeAsAModelOfTheirOwn() async throws {
        let library = ModelLibrary(root: root)
        // The drawer has no portraits here.
        try await install("one-function", interface: 3, params: [:], in: library)
        let before = try await draw(with: library)
        XCTAssertEqual(before.face, grey, accuracy: 12)
        try await install("faces", as: ModelCatalog.animePortrait, version: 1, interface: 1, params: [:], in: library)
        let after = try await draw(with: library)
        XCTAssertEqual(after.corner, grey, accuracy: 12)
        XCTAssertEqual(after.face, 255 - grey, accuracy: 25)
    }

    func testSettingsChangeTheModelInUseWithoutANewDownload() async throws {
        let library = ModelLibrary(root: root)
        try await install("one-function", interface: 3, params: ["portrait": 1], in: library)
        library.use([.init(id: "animeturbo", version: 4, params: ["portraitStrength": 0, "brightness": -0.2, "sharpen": 0])])
        let dimmed = try await draw(with: library)
        XCTAssertLessThan(dimmed.corner, grey - 20)
        XCTAssertEqual(dimmed.face, dimmed.corner, accuracy: 4, "no portrait at strength 0")

        library.use([.init(id: "animeturbo", version: 3, params: ["off": 1])])
        XCTAssertNotNil(TurboRenderer(library: library, memory: 8 << 30), "for another version")
        library.use([.init(id: "animeturbo", params: ["off": 1])])
        let reopened = ModelLibrary(root: root)
        XCTAssertNil(TurboRenderer(library: reopened, memory: 8 << 30), "switched off, and still after the app was closed")
        reopened.removeUnused()
        reopened.use([])
        XCTAssertNotNil(TurboRenderer(library: reopened, memory: 8 << 30), "its files are kept for when it is on again")
    }

    func testSettingsReachTheModelsInsideTheApp() throws {
        let json = """
        {"schema": 1, "packs": [], "settings": [
          {"id": "anime", "params": {"topPad": 96, "saturation": 1.1}},
          {"id": "anime", "version": 999, "params": {"topPad": 0}},
          {"id": "sharpen", "minAppBuild": 100, "params": {"chips": 1}},
          {"id": "message", "testersOnly": true, "params": {"temperature": 0.7}},
          {"id": "unknown", "params": {}}]}
        """
        let manifest = try ModelManifest.decode(Data(json.utf8))
        XCTAssertEqual(ModelUpdatePlanner.settings(in: manifest, appBuild: 60, testing: false).map(\.id), ["anime", "anime"])
        XCTAssertEqual(ModelUpdatePlanner.settings(in: manifest, appBuild: 100, testing: true).count, 4)
        let library = ModelLibrary(root: root)
        let usual = try XCTUnwrap(BundledStudentRenderer(library: library))
        library.use(ModelUpdatePlanner.settings(in: manifest, appBuild: 60, testing: false))
        let tuned = try XCTUnwrap(BundledStudentRenderer(library: library))
        XCTAssertEqual(tuned.modelURL, usual.modelURL)
        XCTAssertEqual(tuned.topPad, 96)
        XCTAssertEqual(tuned.finish.saturation, 1.1)
        library.use([])
        XCTAssertEqual(try XCTUnwrap(BundledStudentRenderer(library: library)).topPad, BundledStudentRenderer.topPad)
    }

    func testNumbersStayWithinSafeLimits() {
        let wild: [String: Double] = ["overlap": 9999, "longSide": 1e9, "coarse": 0, "overview": -3, "contrast": 40, "portraitFaces": .infinity]
        let layout = TurboTiles.Layout(tile: 512, wild)
        XCTAssertEqual(layout.overlap, 256)
        XCTAssertEqual(layout.longSide, 2048)
        XCTAssertEqual(layout.coarse, 8)
        XCTAssertEqual(layout.overview, 0)
        XCTAssertEqual(TurboTiles.Layout(tile: 768, [:]).overlap, 192)
        XCTAssertEqual(TurboTiles.Layout(tile: 1024, ["longSide": 512]).longSide, 1024, "at least one tile")
        XCTAssertEqual(DrawingFinish(wild).contrast, 1.5)
        XCTAssertEqual(PortraitPass.Numbers(wild).maxFaces, PortraitPass.maxFaces)
        XCTAssertEqual(ModelChips.order([:]), [.all, .cpuAndGPU])
        XCTAssertEqual(ModelChips.order(["chips": 312]), [.cpuAndNeuralEngine, .cpuAndGPU, .all])
        XCTAssertEqual(ModelChips.order(["chips": 9]), [.all, .cpuAndGPU])
        XCTAssertEqual(ModelChips.units(["chips": 1, "found": 2], found: "found"), .cpuAndGPU, "what was found is not wanted any more")
        XCTAssertEqual(ModelChips.units(["found": 1], found: "found"), .cpuAndGPU)
        let pack = ModelManifest.Pack(id: "animeturbo", version: 4, interface: 3, params: ["minimumFreeMB": 900],
                                      files: [.init(path: "", url: "", size: 700_000_000, sha256: "")])
        XCTAssertEqual(ModelLibrary.roomNeeded(for: pack), 900_000_000)
        var usual = pack
        usual.params = nil
        XCTAssertEqual(ModelLibrary.roomNeeded(for: usual), 2_660_000_000)
    }
}
#endif
