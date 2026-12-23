import CoreML
import CoreVideo
import Foundation
import os
import UIKit

extension Notification.Name {
    /// Posted on the main thread after a downloaded model pack is put in use.
    static let modelsDidChange = Notification.Name("CornerPostcard.modelsDidChange")
}

/// Where the app finds each model: a newer downloaded version when there is one, otherwise the copy inside the
/// app. Every model in the app is looked up here, so a new model can arrive without a new App Store build.
final class ModelLibrary: @unchecked Sendable {
    static let shared = ModelLibrary()

    enum InstallError: LocalizedError {
        case missingFile(String)
        case wrongFeatures(String)
        case notEnoughMemory

        var errorDescription: String? {
            if case .notEnoughMemory = self { return String(localized: "这台 iPhone 的内存不够运行新模型，会继续用原来的模型。") }
            return String(localized: "新模型无法使用，已保留原来的模型。")
        }
    }

    let root: URL
    private let bundle: Bundle
    private let lock = NSLock()
    private var installed: InstalledModels

    init(root: URL? = nil, bundle: Bundle = .main) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.root = root ?? support.appendingPathComponent("Models", isDirectory: true)
        self.bundle = bundle
        installed = Self.read(self.root.appendingPathComponent("installed.json")) ?? InstalledModels()
    }

    var installedModels: InstalledModels {
        lock.lock()
        defer { lock.unlock() }
        return installed
    }

    /// The compiled model (or other file) by the name the app reads it by, such as `AnimeStudent` or
    /// `MessageVocab` with extension `json`.
    func url(for name: String, withExtension ext: String = "mlmodelc") -> URL? {
        if let found = ModelCatalog.pack(holding: name), found.item.installedName == name + "." + ext {
            let pack = found.pack, item = found.item
            let state = installedModels
            if ModelUpdatePlanner.usesDownload(pack, installed: state), let entry = state.packs[pack.id] {
                let file = folder(pack.id, entry.version).appendingPathComponent(item.installedName)
                if FileManager.default.fileExists(atPath: file.path) { return file }
            }
        }
        return bundle.url(forResource: name, withExtension: ext)
    }

    /// Tuning numbers that came with the downloaded version of a pack; empty for the bundled one.
    func params(_ packID: String) -> [String: Double] {
        guard let spec = ModelCatalog.pack(packID) else { return [:] }
        let state = installedModels
        guard ModelUpdatePlanner.usesDownload(spec, installed: state) else { return [:] }
        return state.packs[packID]?.params ?? [:]
    }

    func folder(_ packID: String, _ version: Int) -> URL {
        root.appendingPathComponent(packID, isDirectory: true).appendingPathComponent("v\(version)", isDirectory: true)
    }

    /// Compiles and checks the downloaded files in `staging` (laid out as the manifest's paths), then puts the
    /// pack in use. Nothing changes if any model fails to compile, load or match the feature names the app needs.
    func install(_ pack: ModelManifest.Pack, from staging: URL) async throws {
        guard let spec = ModelCatalog.pack(pack.id) else { throw InstallError.missingFile(pack.id) }
        let manager = FileManager.default
        let target = folder(pack.id, pack.version)
        let building = root.appendingPathComponent(".building-\(pack.id)-\(pack.version)", isDirectory: true)
        try? manager.removeItem(at: building)
        try manager.createDirectory(at: building, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: building) }
        for item in spec.items {
            let source = staging.appendingPathComponent(item.file)
            guard manager.fileExists(atPath: source.path) else { throw InstallError.missingFile(item.file) }
            let destination = building.appendingPathComponent(item.installedName)
            if item.isModel {
                let compiled = try await MLModel.compileModel(at: source)
                defer { try? manager.removeItem(at: compiled) }
                // A large one is checked where it will stay, below.
                if spec.minimumMemory == 0 { try Self.check(compiled, item: item) }
                try manager.moveItem(at: compiled, to: destination)
            } else {
                try manager.copyItem(at: source, to: destination)
            }
        }
        try? manager.removeItem(at: target)
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: building, to: target)
        if spec.minimumMemory > 0 {
            do {
                try Self.makeRoom(for: pack.size)
                // If iOS closes the app during this, the version is not tried again (ModelTrial).
                let trial = ModelTrial.Watch(pack.id, pack.version)
                defer { trial.stop() }
                for item in spec.items where item.isModel {
                    let compiled = target.appendingPathComponent(item.installedName)
                    let configuration = MLModelConfiguration()
                    configuration.computeUnits = .all
                    try Self.prepare(compiled, item: item, configuration: configuration)
                    // One after the other, so the two functions are never in memory together.
                    if #available(iOS 18.0, *), PortraitPass.isAvailable(params: pack.params ?? [:]) {
                        try Self.prepare(compiled, item: item, configuration: PortraitPass.configuration())
                    }
                }
            } catch {
                try? manager.removeItem(at: target)
                throw error
            }
        }
        var root = self.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)

        try commit(pack)
        await MainActor.run { NotificationCenter.default.post(name: .modelsDidChange, object: self) }
    }

    /// Records the pack as in use, on disk and in memory.
    private func commit(_ pack: ModelManifest.Pack) throws {
        lock.lock()
        defer { lock.unlock() }
        var state = installed
        state.packs[pack.id] = .init(version: pack.version, interface: pack.interface, params: pack.params)
        try JSONEncoder().encode(state).write(to: root.appendingPathComponent("installed.json"), options: .atomic)
        installed = state
    }

    /// A pack that was downloaded and is in use, with the room it takes.
    struct Downloaded: Identifiable, Equatable, Sendable {
        let id: String
        let version: Int
        let size: Int64
    }

    /// The downloads in use, for the list in 我的.
    func downloaded() async -> [Downloaded] {
        let state = installedModels
        return await Task.detached(priority: .userInitiated) { [self] in
            ModelCatalog.all.compactMap { spec -> Downloaded? in
                guard ModelUpdatePlanner.usesDownload(spec, installed: state), let entry = state.packs[spec.id] else { return nil }
                return Downloaded(id: spec.id, version: entry.version, size: Self.size(of: folder(spec.id, entry.version)))
            }
        }.value
    }

    /// Takes a downloaded pack off this iPhone; the app goes back to its own copy.
    func remove(_ packID: String) {
        lock.lock()
        installed.packs[packID] = nil
        let state = installed
        lock.unlock()
        try? JSONEncoder().encode(state).write(to: root.appendingPathComponent("installed.json"), options: .atomic)
        try? FileManager.default.removeItem(at: root.appendingPathComponent(packID, isDirectory: true))
        NotificationCenter.default.post(name: .modelsDidChange, object: self)
    }

    private static func size(of folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Room left on this iPhone for something the person asked for.
    var freeSpace: Int64? {
        try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    /// Removes versions that are no longer in use (an older download, or one the app's bundle has overtaken)
    /// and leftovers of interrupted downloads older than a week (newer ones are picked up again). Called at launch, before any model is loaded.
    func removeUnused() {
        let manager = FileManager.default
        let state = installedModels
        guard let packs = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for folder in packs {
            let name = folder.lastPathComponent
            if name == "installed.json" { continue }
            if name.hasPrefix(".download-"), !ModelCatalog.withdrawn.contains(String(name.dropFirst(".download-".count))),
               let touched = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(touched) < 7 * 86_400 { continue }
            guard let spec = ModelCatalog.pack(name) else {
                try? manager.removeItem(at: folder)
                continue
            }
            let keep = ModelUpdatePlanner.usesDownload(spec, installed: state) ? state.packs[name].map { "v\($0.version)" } : nil
            for version in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where version.lastPathComponent != keep {
                try? manager.removeItem(at: version)
            }
        }
    }

    /// A large model is loaded only when this iPhone can spare the memory. The tiled one-step drawer (animeturbo v2,
    /// 665 MB) measured 0.53 GB at its peak on a Mac (CPU and GPU; Neural Engine memory is not visible there, and
    /// palettised weights may unpack to about 1.9 GB on it), so 4x the download (about 2.7 GB) leaves a wide margin.
    private static func makeRoom(for size: Int64) throws {
        LoadedModels.releaseAll()
        // 0 where iOS sets no limit, such as the simulator.
        let available = Int64(os_proc_available_memory())
        if available > 0, available < size * 4 { throw InstallError.notEnoughMemory }
    }

    /// The compiled model loads and has every feature the app's code uses.
    @discardableResult
    private static func check(_ compiled: URL, item: ModelPack.Item, configuration: MLModelConfiguration? = nil) throws -> MLModel {
        let cpuOnly = MLModelConfiguration()
        cpuOnly.computeUnits = .cpuOnly
        let configuration = configuration ?? cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: configuration)
        let description = model.modelDescription
        let inputs = Set(description.inputDescriptionsByName.keys), outputs = Set(description.outputDescriptionsByName.keys)
        guard Set(item.inputs).isSubset(of: inputs), Set(item.outputs).isSubset(of: outputs) else {
            throw InstallError.wrongFeatures(item.file)
        }
        return model
    }

    /// Checks a large model and draws one blank picture with it. The first load and the first drawing prepare a model
    /// for this iPhone's hardware, which takes up to a minute. iOS keeps the result for the place the file is at, so
    /// this happens in its final folder and with the settings the drawing uses: under 正在安装, not in the first photo.
    private static func prepare(_ compiled: URL, item: ModelPack.Item, configuration: MLModelConfiguration) throws {
        try autoreleasepool {
            let model = try check(compiled, item: item, configuration: configuration)
            var blank: [String: MLFeatureValue] = [:]
            for (name, input) in model.modelDescription.inputDescriptionsByName {
                guard let image = input.imageConstraint else { return }
                var buffer: CVPixelBuffer?
                CVPixelBufferCreate(nil, image.pixelsWide, image.pixelsHigh, image.pixelFormatType,
                                    [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &buffer)
                guard let buffer else { return }
                blank[name] = MLFeatureValue(pixelBuffer: buffer)
            }
            // Left the app meanwhile: iOS stops the drawing hardware, which says nothing about the model.
            _ = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: blank))
        }
    }

    private static func read(_ url: URL) -> InstalledModels? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(InstalledModels.self, from: data)
    }
}

/// Remembers which large model was being loaded for the first time, so one that closed the app is not tried again.
enum ModelTrial {
    /// Marks the model as being tried while the app is on screen: iOS closing an app in the background is not the
    /// model's fault.
    final class Watch {
        private var observers: [NSObjectProtocol] = []

        init(_ id: String, _ version: Int) {
            ModelTrial.begin(id, version)
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in ModelTrial.end() },
                center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in ModelTrial.begin(id, version) },
            ]
        }

        func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            ModelTrial.end()
        }
    }

    private static let runningKey = "models.trying"
    private static let brokenKey = "models.closedTheApp"

    static func begin(_ id: String, _ version: Int, defaults: UserDefaults = .standard) {
        defaults.set("\(id)-\(version)", forKey: runningKey)
    }

    static func end(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: runningKey)
    }

    /// Versions that closed the app, the one still marked from the last launch included. Asked at launch, before any
    /// model is installed.
    static func broken(defaults: UserDefaults = .standard) -> Set<String> {
        var broken = Set(defaults.stringArray(forKey: brokenKey) ?? [])
        if let running = defaults.string(forKey: runningKey) {
            broken.insert(running)
            defaults.set(broken.sorted(), forKey: brokenKey)
            defaults.removeObject(forKey: runningKey)
        }
        return broken
    }
}
