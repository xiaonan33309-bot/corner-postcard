#if os(iOS) && DEBUG && STREETROAM_MODEL_INSTALL
import CoreImage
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
        let manifest = try ModelManifest.decode(Data(contentsOf: repository.appendingPathComponent("ci/models/manifests/animeturbo-v7.json")))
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
        try await measure(library: library, model: model, picture: picture)
    }

    /// What a larger drawing canvas (the pack's `longSide`) costs. The simulator draws on the Mac's CPU, so the
    /// numbers compare the canvas sizes with each other; they are not an iPhone's.
    private func measure(library: ModelLibrary, model: MLModel, picture: MLFeatureValue) async throws {
        var inputs = ["photo": picture]
        inputs[PortraitPass.input] = try XCTUnwrap(PortraitPass.value(false, for: model))
        let features = try MLDictionaryFeatureProvider(dictionary: inputs)
        try await Self.report("one tile") { _ = try autoreleasepool { try model.prediction(from: features) } }
        let photo = try Self.photo(width: 1280, height: 960)
        let sharpenURL = try XCTUnwrap(library.url(for: BundledStudentRenderer.sharpenResource))
        // 1280 with an overlap of 64 takes as many tiles as 1024 with 128.
        let sizes: [(longSide: Int, overlap: Int)] = [(1024, 128), (1280, 64)]
        for (longSide, overlap) in sizes {
            let layout = TurboTiles.Layout(["longSide": Double(longSide), "overlap": Double(overlap)])
            let canvas = TurboTiles.canvas(width: photo.width, height: photo.height, layout)
            let tiles = TurboTiles.starts(canvas.width, layout).count * TurboTiles.starts(canvas.height, layout).count + 1
            let grey = [UInt8](repeating: 128, count: canvas.width * canvas.height * 4)
            let drawing = try XCTUnwrap(TurboTiles.pixelBuffer(grey, width: canvas.width, height: canvas.height))
            try await Self.report("sharpening \(canvas.width)x\(canvas.height), \(tiles) tiles") {
                let sharp = try autoreleasepool {
                    try BundledStudentRenderer.sharpen(drawing, modelURL: sharpenURL, configuration: MLModelConfiguration())
                }
                XCTAssertEqual(CVPixelBufferGetWidth(try XCTUnwrap(sharp)), canvas.width * 4)
            }
            LoadedModels.release(sharpenURL)
        }
        for (longSide, overlap) in sizes {
            library.use([.init(id: ModelCatalog.animeTurbo.id, params: ["longSide": Double(longSide), "overlap": Double(overlap)])])
            let renderer = try XCTUnwrap(TurboRenderer(library: library, memory: 8 << 30))
            try await Self.report("whole drawing at \(longSide)") {
                let drawn = try await renderer.render(photo) { _ in }
                XCTAssertEqual(drawn.width, BundledStudentRenderer.outputLongEdge)
            }
        }
    }

    private static func photo(width: Int, height: Int) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let i = (y * width + x) * 4
                pixels[i] = UInt8(x * 255 / width); pixels[i + 1] = UInt8(y * 255 / height); pixels[i + 2] = (x / 40 + y / 40) % 2 == 0 ? 200 : 60
            }
        }
        let buffer = try XCTUnwrap(TurboTiles.pixelBuffer(pixels, width: width, height: height))
        let image = CIImage(cvPixelBuffer: buffer)
        return try XCTUnwrap(CIContext().createCGImage(image, from: image.extent))
    }

    /// Prints how long the work took and the most memory the app held while it ran.
    private static func report(_ name: String, _ work: () async throws -> Void) async throws {
        let before = footprint(), start = Date()
        let watch = Task.detached { () -> Double in
            var most = 0.0
            while !Task.isCancelled {
                most = max(most, footprint())
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return most
        }
        do {
            try await work()
        } catch {
            watch.cancel()
            throw error
        }
        let seconds = Date().timeIntervalSince(start)
        watch.cancel()
        let most = await watch.value
        print(String(format: "MEASURE %@: %.1f s, before %.2f GB, most %.2f GB", name, seconds, before, most))
    }

    /// The memory iOS counts against the app, in GB.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1e9
    }
}
#endif
