#if os(iOS) && DEBUG
import XCTest
@testable import StreetRoam

final class ModelUpdateTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)

    private func pack(id: String = "anime", version: Int = 5, interface: Int = 1, minAppBuild: Int? = nil,
                      paths: [String] = ["AnimeStudent.mlpackage/Manifest.json",
                                         "AnimeStudent.mlpackage/Data/com.apple.CoreML/model.mlmodel"]) -> ModelManifest.Pack {
        ModelManifest.Pack(id: id, version: version, interface: interface, minAppBuild: minAppBuild,
                           notes: ["zh-Hans": "夜景更美", "en": "Prettier nights"], params: ["topPad": 160],
                           files: paths.map { .init(path: $0, url: "anime-v\(version)/\($0)", size: 10, sha256: digest) })
    }

    func testManifestDecodesThePublishedFormat() throws {
        let json = """
        {"schema": 1, "packs": [{"id": "anime", "version": 5, "interface": 1, "minAppBuild": 20,
          "notes": {"zh-Hans": "夜景更美"}, "params": {"topPad": 160},
          "files": [{"path": "AnimeStudent.mlpackage/Manifest.json", "url": "https://example.com/a", "size": 617,
                     "sha256": "\(digest)"}]}]}
        """
        let manifest = try ModelManifest.decode(Data(json.utf8))
        XCTAssertEqual(manifest.packs.first?.version, 5)
        XCTAssertEqual(manifest.packs.first?.params?["topPad"], 160)
        XCTAssertEqual(manifest.packs.first?.size, 617)
    }

    func testOffersOnlyNewerCompatiblePacks() {
        let manifest = ModelManifest(schema: 1, packs: [
            pack(version: ModelCatalog.anime.bundledVersion + 1),
            pack(version: ModelCatalog.anime.bundledVersion - 1),  // older than the bundled model
            pack(id: "unknown"),
            pack(id: "viewadjust", version: 9, interface: 3, paths: ["ViewAdjustNet.mlpackage/Manifest.json"]),  // other interface
            pack(id: "sharpen", version: 2, minAppBuild: 999, paths: ["AnimeSharpen.mlpackage/Manifest.json"]),
            pack(id: "viewadjust", version: ModelCatalog.viewAdjust.bundledVersion + 1, interface: 2,
                 paths: ["ViewAdjustNet.mlpackage/Manifest.json"]),
        ])
        let updates = ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30)
        XCTAssertEqual(updates.map(\.id), ["anime", "viewadjust"])
        XCTAssertEqual(updates.first?.pack.version, ModelCatalog.anime.bundledVersion + 1)
        XCTAssertEqual(updates.first?.current, ModelCatalog.anime.bundledVersion)
    }

    func testOneStepDrawerIsOfferedOnlyToIPhonesWithEnoughRAM() {
        let manifest = ModelManifest(schema: 1, packs: [
            // Version 1 closed the app on every iPhone; its interface is out of use.
            pack(id: "animeturbo", version: 1, paths: ["AnimeTurbo.mlpackage/Manifest.json"]),
        ])
        XCTAssertTrue(ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30, memory: 8 << 30, testing: true).isEmpty)
    }

    func testOneStepDrawerNeedsEnoughRAM() {
        let manifest = ModelManifest(schema: 1, packs: [
            pack(id: "animeturbo", version: 2, interface: 2, paths: ["AnimeTurbo.mlpackage/Manifest.json"]),
        ])
        let small = ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30, memory: 6 << 30, testing: true)
        XCTAssertTrue(small.isEmpty)
        let large = ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30, memory: 8 << 30, testing: true)
        XCTAssertEqual(large.map(\.id), ["animeturbo"])
        let oldSystem = ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30, memory: 8 << 30,
                                                   testing: true, system: 17)
        XCTAssertTrue(oldSystem.isEmpty, "the drawer is exported for iOS 18")
        XCTAssertEqual(large.first?.current, 0)
    }

    /// Interface 3: one function that is told by an input whether it draws a portrait.
    func testOneStepDrawerAlsoComesAsOneFunction() {
        func offered(_ interface: Int) -> [ModelUpdate] {
            let one = pack(id: "animeturbo", version: 4, interface: interface, paths: ["AnimeTurbo.mlpackage/Manifest.json"])
            return ModelUpdatePlanner.updates(in: ModelManifest(schema: 1, packs: [one]), installed: InstalledModels(),
                                              appBuild: 60, memory: 8 << 30, testing: true, system: 18)
        }
        XCTAssertEqual(offered(3).map(\.pack.version), [4])
        XCTAssertTrue(offered(4).isEmpty)
        var installed = InstalledModels()
        installed.packs["animeturbo"] = .init(version: 4, interface: 3, params: nil)
        XCTAssertTrue(ModelUpdatePlanner.usesDownload(ModelCatalog.animeTurbo, installed: installed))
        XCTAssertEqual(ModelUpdatePlanner.currentVersion(of: ModelCatalog.animeTurbo, installed: installed), 4)
    }

    func testOneStepDrawerCoversThePhotoWithOverlappingTiles() {
        XCTAssertTrue(TurboTiles.canvas(width: 4032, height: 3024) == (1024, 768))
        XCTAssertTrue(TurboTiles.canvas(width: 3024, height: 4032) == (768, 1024))
        XCTAssertTrue(TurboTiles.canvas(width: 1920, height: 1080) == (1024, 576))
        XCTAssertTrue(TurboTiles.canvas(width: 4000, height: 1000) == (1024, 512))
        XCTAssertEqual(TurboTiles.starts(512), [0])
        XCTAssertEqual(TurboTiles.starts(768), [0, 256])
        XCTAssertEqual(TurboTiles.starts(1024), [0, 256, 512])
        for length in [512, 576, 768, 1000, 1024] {
            let starts = TurboTiles.starts(length)
            XCTAssertEqual(starts.last.map { $0 + TurboTiles.tile }, length, "tiles reach the far edge")
            for (a, b) in zip(starts, starts.dropFirst()) { XCTAssertGreaterThanOrEqual(a + TurboTiles.tile - b, TurboTiles.overlap) }
        }
        // A flat tile stays flat, and the overview sets its broad colour.
        var blend = TurboTiles.Blend(width: 768, height: 512)
        let grey = [UInt8](repeating: 100, count: 512 * 512 * 4)
        for x in TurboTiles.starts(768) { blend.add(grey, x: x, y: 0) }
        let warm = [UInt8]((0 ..< 512 * 512).flatMap { _ in [UInt8(60), 120, 200, 255] })
        let out = blend.finished(overview: warm)
        XCTAssertEqual(Array(out[(256 * 768 + 400) * 4 ..< (256 * 768 + 400) * 4 + 3]), [60, 120, 200])
        XCTAssertNil(TurboRenderer(memory: 4 << 30))
    }

    func testAModelThatClosedTheAppIsNotTriedAgain() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        ModelTrial.begin("animeturbo", 2, defaults: defaults)
        ModelTrial.end(defaults: defaults)
        XCTAssertEqual(ModelTrial.broken(defaults: defaults), [])
        ModelTrial.begin("animeturbo", 2, defaults: defaults)
        XCTAssertEqual(ModelTrial.broken(defaults: defaults), ["animeturbo-2"])
        XCTAssertEqual(ModelTrial.broken(defaults: defaults), ["animeturbo-2"], "still known at the next launch")
    }

    func testAWithdrawnDownloadIsCleared() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in [".download-animeturbo-1", ".download-anime-99"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        ModelLibrary(root: root).removeUnused()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [".download-anime-99"])
    }

    func testDownloadedVersionIsNotOfferedAgain() {
        let newer = ModelCatalog.anime.bundledVersion + 1
        let manifest = ModelManifest(schema: 1, packs: [pack(version: newer)])
        var installed = InstalledModels()
        installed.packs["anime"] = .init(version: newer, interface: 1, params: nil)
        XCTAssertTrue(ModelUpdatePlanner.updates(in: manifest, installed: installed, appBuild: 30).isEmpty)
        installed.packs["anime"] = .init(version: newer + 1, interface: 1, params: nil)
        XCTAssertTrue(ModelUpdatePlanner.updates(in: manifest, installed: installed, appBuild: 30).isEmpty)
    }

    func testNewerSchemaIsIgnored() {
        let manifest = ModelManifest(schema: ModelManifest.currentSchema + 1, packs: [pack(version: 9)])
        XCTAssertTrue(ModelUpdatePlanner.updates(in: manifest, installed: InstalledModels(), appBuild: 30).isEmpty)
    }

    func testBundleWinsOverOlderOrOtherInterfaceDownloads() {
        var installed = InstalledModels()
        installed.packs["anime"] = .init(version: ModelCatalog.anime.bundledVersion, interface: 1, params: nil)
        XCTAssertFalse(ModelUpdatePlanner.usesDownload(ModelCatalog.anime, installed: installed))
        installed.packs["anime"] = .init(version: 99, interface: 0, params: nil)
        XCTAssertFalse(ModelUpdatePlanner.usesDownload(ModelCatalog.anime, installed: installed))
        installed.packs["anime"] = .init(version: 99, interface: 1, params: nil)
        XCTAssertTrue(ModelUpdatePlanner.usesDownload(ModelCatalog.anime, installed: installed))
    }

    func testRejectsUnsafeOrIncompletePacks() {
        XCTAssertFalse(ModelUpdatePlanner.isSafe("../x"))
        XCTAssertFalse(ModelUpdatePlanner.isSafe("/etc/passwd"))
        XCTAssertFalse(ModelUpdatePlanner.isSafe("A.mlpackage/../../x"))
        XCTAssertFalse(ModelUpdatePlanner.isSafe("A.mlpackage//x"))
        XCTAssertFalse(ModelUpdatePlanner.isSafe("A.mlpackage/.hidden"))
        XCTAssertTrue(ModelUpdatePlanner.isSafe("AnimeStudent.mlpackage/Data/com.apple.CoreML/weights/weight.bin"))
        XCTAssertFalse(ModelUpdatePlanner.isValid(pack(paths: ["Other.mlpackage/Manifest.json"]), for: ModelCatalog.anime))
        XCTAssertFalse(ModelUpdatePlanner.isValid(pack(paths: ["AnimeStudent.mlpackage/../x"]), for: ModelCatalog.anime))
        // The message pack must carry all three of its files.
        XCTAssertFalse(ModelUpdatePlanner.isValid(pack(id: "message", paths: ["MessageEncoder.mlpackage/Manifest.json"]),
                                                  for: ModelCatalog.message))
        var bad = pack()
        bad.files[0].sha256 = "XYZ"
        XCTAssertFalse(ModelUpdatePlanner.isValid(bad, for: ModelCatalog.anime))
    }

    func testNotesFollowTheAppLanguage() {
        let p = pack()
        XCTAssertEqual(ModelUpdatePlanner.notes(p, language: "en"), "Prettier nights")
        XCTAssertEqual(ModelUpdatePlanner.notes(p, language: "zh-Hans"), "夜景更美")
        XCTAssertEqual(ModelUpdatePlanner.notes(p, language: "ja"), "夜景更美")
        XCTAssertEqual(ModelUpdatePlanner.notes(p, language: "fr"), "Prettier nights")
        XCTAssertEqual(ModelUpdatePlanner.notes(p, language: "pt-BR"), "Prettier nights")
    }

    func testLibraryUsesTheDownloadOnlyWhenItIsInUse() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("models-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let version = ModelCatalog.message.bundledVersion + 1
        let folder = root.appendingPathComponent("message/v\(version)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[\"x\"]".utf8).write(to: folder.appendingPathComponent("MessageVocab.json"))
        let stale = root.appendingPathComponent("message/v1")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let abandoned = root.appendingPathComponent(".download-anime-5"), halfway = root.appendingPathComponent(".download-anime-6")
        for download in [abandoned, halfway] {
            try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)], ofItemAtPath: abandoned.path)

        let bundle = Bundle(for: AppModel.self)
        let before = ModelLibrary(root: root, bundle: bundle)
        XCTAssertEqual(before.url(for: "MessageVocab", withExtension: "json"), bundle.url(forResource: "MessageVocab", withExtension: "json"))

        var state = InstalledModels()
        state.packs["message"] = .init(version: version, interface: ModelCatalog.message.interface, params: ["temperature": 0.8])
        try JSONEncoder().encode(state).write(to: root.appendingPathComponent("installed.json"))
        let library = ModelLibrary(root: root, bundle: bundle)
        XCTAssertEqual(library.url(for: "MessageVocab", withExtension: "json")?.standardizedFileURL,
                       folder.appendingPathComponent("MessageVocab.json").standardizedFileURL)
        XCTAssertEqual(library.params("message")["temperature"], 0.8)
        XCTAssertTrue(library.params("anime").isEmpty)

        library.removeUnused()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: halfway.path), "a download from today can go on")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("MessageVocab.json").path))
    }

    func testSHA256MatchesTheKnownDigest() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try ModelUpdater.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    private func item(_ whole: Data, in root: URL) throws -> ModelDownloads.Item {
        let copy = root.appendingPathComponent("digest")
        try whole.write(to: copy)
        return .init(folder: ".download-anime-9", url: URL(string: "https://models.invalid/weight.bin")!,
                     size: Int64(whole.count), sha256: try ModelUpdater.sha256(of: copy))
    }

    private func downloads(_ root: URL) -> ModelDownloads {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlakyServer.self]
        configuration.httpMaximumConnectionsPerHost = 1
        return ModelDownloads(root: root, configuration: configuration, pieceSize: 100_000)
    }

    func testInterruptedDownloadFetchesOnlyWhatIsMissing() async throws {
        let whole = Data((0..<450_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("resume-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let item = try item(whole, in: root)
        FlakyServer.reset(file: whole, failingFrom: 200_000)

        do {
            try await downloads(root).fetch([item]) { _ in }
            XCTFail("the connection was lost")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
        }
        // Pieces still on their way when the first one failed arrive or fail on their own.
        try await Task.sleep(for: .seconds(1))
        // A new object, as after the app was closed and opened again.
        let again = downloads(root)
        XCTAssertEqual(again.keptBytes(item), 200_000)

        FlakyServer.reset(file: whole, failingFrom: nil)
        try await again.fetch([item]) { _ in }
        XCTAssertEqual(Set(FlakyServer.ranges), ["bytes=200000-299999", "bytes=300000-399999", "bytes=400000-449999"])
        XCTAssertEqual(again.keptBytes(item), 450_000)

        let file = ModelManifest.File(path: "AnimeStudent.mlpackage/weight.bin", url: "", size: item.size, sha256: item.sha256)
        let place = root.appendingPathComponent(item.folder).appendingPathComponent(file.path)
        try await ModelUpdater.put(item, to: place, as: file, from: again)
        XCTAssertEqual(try Data(contentsOf: place), whole)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(item.folder).path),
                       ["AnimeStudent.mlpackage"], "no piece is left behind")
    }

    /// A failed installation keeps the downloaded files: 重试 installs again without downloading again.
    @MainActor
    func testAFailedInstallationKeepsTheDownload() async throws {
        // Not a model, so Core ML refuses it.
        let whole = Data((0..<250_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keep-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let version = ModelCatalog.anime.bundledVersion + 1
        let file = ModelManifest.File(path: "AnimeStudent.mlpackage/Manifest.json", url: "https://models.invalid/weight.bin",
                                      size: Int64(whole.count), sha256: try item(whole, in: root).sha256)
        let pack = ModelManifest.Pack(id: "anime", version: version, interface: ModelCatalog.anime.interface, files: [file])
        FlakyServer.reset(file: whole, failingFrom: nil,
                          manifest: try JSONEncoder().encode(ModelManifest(schema: 1, packs: [pack])))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlakyServer.self]
        let suite = "keep-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let updater = ModelUpdater(library: ModelLibrary(root: root), manifestURL: URL(string: "https://models.invalid/manifest.json")!,
                                   session: URLSession(configuration: configuration), appBuild: 99, defaults: defaults,
                                   downloads: downloads(root))
        updater.askPermission = {}
        func wait(until done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(done(), "\(updater.state)")
        }
        updater.check(force: true)
        try await wait { if case .offering = updater.state { return true } else { return false } }
        updater.start(cellular: true)
        try await wait { updater.canRetry }
        XCTAssertTrue(updater.keepsFiles)
        XCTAssertNotNil(updater.failureDetail)
        XCTAssertTrue(updater.needsAnswer)
        XCTAssertEqual(FlakyServer.ranges.count, 3)

        updater.retry()
        XCTAssertFalse(updater.canRetry)
        try await wait { updater.canRetry }
        XCTAssertEqual(FlakyServer.ranges.count, 3, "nothing is downloaded a second time")
        XCTAssertNil(updater.library.installedModels.packs["anime"], "the app keeps its own model")
    }

    /// A model published while the app stays in memory is offered when the app is opened again, and looking by hand
    /// works a second time too.
    @MainActor
    func testAModelPublishedLaterIsFoundWithoutRelaunching() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("later-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "later-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlakyServer.self]
        func updater(every interval: TimeInterval) -> ModelUpdater {
            ModelUpdater(library: ModelLibrary(root: root), manifestURL: URL(string: "https://models.invalid/manifest.json")!,
                         session: URLSession(configuration: configuration), appBuild: 99, defaults: defaults,
                         downloads: downloads(root), checkInterval: interval)
        }
        func finish(_ updater: ModelUpdater) async throws {
            for _ in 0..<100 where updater.checking { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(updater.checking)
        }
        let file = ModelManifest.File(path: "AnimeStudent.mlpackage/Manifest.json", url: "https://models.invalid/weight.bin",
                                      size: 10, sha256: String(repeating: "a", count: 64))
        let pack = ModelManifest.Pack(id: "anime", version: ModelCatalog.anime.bundledVersion + 1,
                                      interface: ModelCatalog.anime.interface, files: [file])
        let empty = try JSONEncoder().encode(ModelManifest(schema: 1, packs: []))
        let filled = try JSONEncoder().encode(ModelManifest(schema: 1, packs: [pack]))

        let often = updater(every: 0), seldom = updater(every: 3600)
        FlakyServer.reset(file: Data(), failingFrom: nil, manifest: empty)
        often.check(); seldom.check(force: true)
        try await finish(often); try await finish(seldom)
        XCTAssertEqual(often.state, .idle)
        XCTAssertTrue(seldom.lookedUp)

        FlakyServer.reset(file: Data(), failingFrom: nil, manifest: filled)
        often.check(); seldom.check()
        try await finish(often); try await finish(seldom)
        XCTAssertEqual(often.totalSize, 10, "\(often.state)")
        XCTAssertEqual(seldom.state, .idle, "not again so soon by itself")
        seldom.check(force: true)
        try await finish(seldom)
        XCTAssertEqual(seldom.totalSize, 10, "\(seldom.state)")
    }

    func testACompiledModelStillToBePreparedIsKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("built-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ModelLibrary(root: root)
        let version = ModelCatalog.anime.bundledVersion + 1
        let (waiting, left) = (library.folder("anime", version), library.folder("anime", version + 1))
        for folder in [waiting, left, root.appendingPathComponent(".download-anime-\(version)")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        library.removeUnused()
        XCTAssertTrue(FileManager.default.fileExists(atPath: waiting.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path), "nothing left to install it from")
    }

    func testTheLogStaysShortAndHoldsNoFolders() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/log.txt")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        for index in 0..<600 { DiagnosticLog.write("step \(index) in \(NSHomeDirectory())/Library " + String(repeating: "x", count: 100), to: file) }
        let text = try XCTUnwrap(DiagnosticLog.text(of: file))
        XCTAssertLessThan(text.utf8.count, 49_000)
        XCTAssertTrue(text.hasPrefix("Corner Postcard "), "which app, iPhone and iOS")
        XCTAssertTrue(text.contains("step 599 in ~/Library"))
        XCTAssertFalse(text.contains(NSHomeDirectory()))
    }

    func testHeavyWorkRunsOneAtATime() async throws {
        let gate = ModelGate()
        let running = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try? await gate.run {
                        running.enter()
                        try await Task.sleep(for: .milliseconds(20))
                        running.leave()
                    }
                }
            }
        }
        XCTAssertEqual(running.most, 1)
        XCTAssertEqual(running.total, 5)
        // Someone who gives up while waiting does not hold up the next.
        let long = Task { try await gate.run { try await Task.sleep(for: .milliseconds(300)) } }
        try await Task.sleep(for: .milliseconds(50))
        let impatient = Task { try await gate.run { running.enter() } }
        try await Task.sleep(for: .milliseconds(50))
        impatient.cancel()
        do {
            try await impatient.value
            XCTFail("it was cancelled")
        } catch is CancellationError {}
        try await long.value
        try await gate.run { running.enter() }
        XCTAssertEqual(running.total, 6)
    }

    func testPausedDownloadKeepsItsPieces() async throws {
        let whole = Data(repeating: 9, count: 300_000)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pause-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let item = try item(whole, in: root)
        FlakyServer.reset(file: whole, failingFrom: nil, stallingFrom: 100_000)
        let downloads = downloads(root)
        let work = Task { try await downloads.fetch([item]) { _ in } }
        // Bytes count as progress a moment before their piece is on disk, so look at the disk.
        for _ in 0..<200 where downloads.keptBytes(item) < 100_000 { try await Task.sleep(for: .milliseconds(50)) }
        work.cancel()
        do {
            try await work.value
            XCTFail("it was paused")
        } catch is CancellationError {}
        XCTAssertEqual(downloads.keptBytes(item), 100_000)
    }

    func testAnimeParamsAreClampedToWhatTheModelAccepts() {
        let numbers = DarkLift.Numbers(["darkLuma": 0.3, "targetLuma": 5, "minimumGamma": .nan])
        XCTAssertEqual(numbers.darkLuma, 0.3)
        XCTAssertEqual(numbers.targetLuma, DarkLift.targetLuma)
        XCTAssertEqual(numbers.minimumGamma, DarkLift.minimumGamma)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0, highest = 0, sum = 0
    var most: Int { lock.withLock { highest } }
    var total: Int { lock.withLock { sum } }
    func enter() { lock.withLock { now += 1; sum += 1; highest = max(highest, now) } }
    func leave() { lock.withLock { now -= 1 } }
}

/// Serves pieces of one file, losing the connection for those from `failingFrom` on and never answering for those
/// from `stallingFrom` on.
private final class FlakyServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var file = Data()
    nonisolated(unsafe) private static var failingFrom: Int?
    nonisolated(unsafe) private static var stallingFrom: Int?
    nonisolated(unsafe) private static var asked: [String] = []

    static var ranges: [String] { lock.withLock { asked } }

    nonisolated(unsafe) private static var manifest: Data?

    static func reset(file: Data, failingFrom: Int?, stallingFrom: Int? = nil, manifest: Data? = nil) {
        lock.withLock {
            self.manifest = manifest
            self.file = file
            self.failingFrom = failingFrom
            self.stallingFrom = stallingFrom
            asked = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "models.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if request.url?.lastPathComponent == "manifest.json", let manifest = Self.lock.withLock({ Self.manifest }) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: manifest)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let range = request.value(forHTTPHeaderField: "Range") ?? ""
        let ends = range.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
        let (file, failing, stalling) = Self.lock.withLock {
            Self.asked.append(range)
            return (Self.file, Self.failingFrom, Self.stallingFrom)
        }
        guard ends.count == 2 else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if let stalling, ends[0] >= stalling { return }
        if let failing, ends[0] >= failing {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Range": "bytes \(ends[0])-\(ends[1])/\(file.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: file.subdata(in: ends[0]..<ends[1] + 1))
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
