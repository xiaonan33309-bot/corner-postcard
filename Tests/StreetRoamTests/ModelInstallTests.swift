#if os(iOS) && DEBUG && STREETROAM_MODEL_INSTALL
import CoreML
import XCTest
@testable import StreetRoam

/// Installs the one-step drawer from its release with the app's own code, whether or not it is offered right now
/// (ci/models/manifests keeps its manifest). It downloads about 700 MB, so it runs only when
/// ios.yml is dispatched with model_install.
final class ModelInstallTests: XCTestCase {
    func testThePublishedDrawerInstalls() async throws {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        // The simulator can read the repository.
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try ModelManifest.decode(Data(contentsOf: repository.appendingPathComponent("ci/models/manifests/animeturbo-v5.json")))
        let pack = try XCTUnwrap(manifest.packs.first { $0.id == ModelCatalog.animeTurbo.id })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("install-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent(".download-test", isDirectory: true)
        for file in pack.files {
            let url = try XCTUnwrap(URL(string: file.url))
            let (arrived, _) = try await URLSession.shared.download(from: url)
            let place = staging.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: arrived, to: place)
            XCTAssertEqual(try ModelUpdater.sha256(of: place), file.sha256, file.path)
        }
        let library = ModelLibrary(root: root)
        let start = Date()
        do {
            try await library.install(pack, from: staging)
        } catch {
            print("INSTALL iOS \(system) version \(pack.version) failed: \(error) | \(error as NSError)")
            throw error
        }
        print("INSTALL iOS \(system) version \(pack.version) ok in \(Int(Date().timeIntervalSince(start))) s")
        XCTAssertEqual(library.installedModels.packs[pack.id]?.version, pack.version)
        // One function draws both: the same picture must come out drawn, and not alike, for 0 and 1.
        let compiled = library.folder(pack.id, pack.version).appendingPathComponent("AnimeTurbo.mlmodelc")
        let model = try MLModel(contentsOf: compiled, configuration: MLModelConfiguration())
        XCTAssertTrue(PortraitPass.isBuiltIn(model))
        let tile = TurboTiles.tile
        var photo = [UInt8](repeating: 255, count: tile * tile * 4)
        for y in 0 ..< tile {
            for x in 0 ..< tile {
                let i = (y * tile + x) * 4
                photo[i] = UInt8(x / 2); photo[i + 1] = UInt8(y / 2); photo[i + 2] = (x / 64 + y / 64) % 2 == 0 ? 200 : 60
            }
        }
        let picture = MLFeatureValue(pixelBuffer: try XCTUnwrap(TurboTiles.pixelBuffer(photo, width: tile, height: tile)))
        func draw(portrait: Bool) throws -> [UInt8] {
            var inputs = ["photo": picture]
            inputs[PortraitPass.input] = try XCTUnwrap(PortraitPass.value(portrait, for: model))
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
            let buffer = try XCTUnwrap(output.featureValue(for: "anime")?.imageBufferValue)
            return try XCTUnwrap(TurboTiles.bgra(buffer, width: tile, height: tile))
        }
        let scene = try draw(portrait: false), face = try draw(portrait: true)
        for (name, drawn) in [("scene", scene), ("portrait", face)] {
            let blue = stride(from: 0, to: drawn.count, by: 4).map { drawn[$0] }
            XCTAssertGreaterThan(Int(blue.max() ?? 0) - Int(blue.min() ?? 0), 60, "\(name) came out blank")
        }
        XCTAssertNotEqual(scene, face)
        print("INSTALL both drawings work")
    }
}
#endif
