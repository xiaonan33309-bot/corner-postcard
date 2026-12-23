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
        /// A model that would not load, with the step and Core ML's own words.
        case unusable(String)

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
            if ModelUpdatePlanner.usesDownload(pack, installed: state), !state.params(pack).isOn("off", false), let entry = state.packs[pack.id] {
                let file = folder(pack.id, entry.version).appendingPathComponent(item.installedName)
                if FileManager.default.fileExists(atPath: file.path) { return file }
            }
        }
        return bundle.url(forResource: name, withExtension: ext)
    }

    /// Tuning numbers that came with the downloaded version of a pack, or were sent for the version in use.
    func params(_ packID: String) -> [String: Double] {
        guard let spec = ModelCatalog.pack(packID) else { return [:] }
        return installedModels.params(spec)
    }

    /// Puts the manifest's settings in use. Posts `modelsDidChange` when they are not the ones in use already.
    func use(_ settings: [ModelManifest.Settings]) {
        lock.lock()
        let old = installed.settings ?? []
        guard old != settings else { return lock.unlock() }
        var state = installed
        state.settings = settings.isEmpty ? nil : settings
        installed = state
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: root.appendingPathComponent("installed.json"), options: .atomic)
        lock.unlock()
        // With other numbers the large model gets another chance on an iPhone where it failed.
        let drawer = ModelCatalog.animeTurbo.id
        if old.filter({ $0.id == drawer }) != settings.filter({ $0.id == drawer }) { TurboGuard.forget() }
        DiagnosticLog.write("settings for \(settings.map(\.id).joined(separator: ", "))")
        NotificationCenter.default.post(name: .modelsDidChange, object: self)
    }

    func folder(_ packID: String, _ version: Int) -> URL {
        root.appendingPathComponent(packID, isDirectory: true).appendingPathComponent("v\(version)", isDirectory: true)
    }

    /// What installing a pack goes through, for a progress bar that follows the steps really finished: Core ML says
    /// nothing while it works on one.
    enum InstallStep: Int, CaseIterable, Sendable {
        case checking, compiling, preparing, preparingPortraits
    }

    /// Compiles the downloaded files in `staging` (laid out as the manifest's paths) to the pack's final folder. This
    /// needs only the processor, so it also works while the app is in the background. Done once: a later try finds it.
    func build(_ pack: ModelManifest.Pack, from staging: URL) async throws {
        guard let spec = ModelCatalog.pack(pack.id) else { throw InstallError.missingFile(pack.id) }
        let manager = FileManager.default
        let target = folder(pack.id, pack.version)
        // It is moved there complete, below.
        if manager.fileExists(atPath: target.path) { return }
        let building = root.appendingPathComponent(".building-\(pack.id)-\(pack.version)", isDirectory: true)
        try? manager.removeItem(at: building)
        try manager.createDirectory(at: building, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: building) }
        for item in spec.items {
            let source = staging.appendingPathComponent(item.file)
            guard manager.fileExists(atPath: source.path) else { throw InstallError.missingFile(item.file) }
            let destination = building.appendingPathComponent(item.installedName)
            if item.isModel {
                DiagnosticLog.write("compiling \(item.file)")
                let compiled = try await MLModel.compileModel(at: source)
                defer { try? manager.removeItem(at: compiled) }
                // A large one is checked where it will stay, in `install`.
                if spec.minimumMemory == 0 { try Self.check(compiled, item: item) }
                try manager.moveItem(at: compiled, to: destination)
            } else {
                try manager.copyItem(at: source, to: destination)
            }
        }
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: building, to: target)
    }

    /// Builds the pack if that is still to do, prepares a large model for this iPhone and puts the pack in use.
    /// Nothing changes if any model fails to compile, load or match the feature names the app needs. The person goes
    /// on using the app meanwhile: `whenQuiet` returns when a large model may be prepared, and is asked again before
    /// each step.
    func install(_ pack: ModelManifest.Pack, from staging: URL, step: @Sendable (InstallStep) async -> Void = { _ in },
                 whenQuiet: @Sendable () async throws -> Void = {}) async throws {
        guard let spec = ModelCatalog.pack(pack.id) else { throw InstallError.missingFile(pack.id) }
        await step(.compiling)
        try await build(pack, from: staging)
        let target = folder(pack.id, pack.version)
        var pack = pack
        if spec.minimumMemory > 0 {
            var params = pack.params ?? [:]
            do {
                for var item in spec.items where item.isModel {
                    if pack.interface == PortraitPass.oneFunctionInterface { item.inputs.append(PortraitPass.input) }
                    let compiled = target.appendingPathComponent(item.installedName)
                    await step(.preparing)
                    let units = try await Self.prepareWhereItRuns(compiled, item: item, of: pack, order: ModelChips.order(params),
                                                                  whenQuiet: whenQuiet) { units in
                        let configuration = MLModelConfiguration()
                        configuration.computeUnits = units
                        return configuration
                    }
                    params[Self.foundUnits] = Double(units.rawValue)
                    // One after the other, so the two functions are never in memory together.
                    if #available(iOS 18.0, *), PortraitPass.isAvailable(params: params),
                       pack.interface != PortraitPass.oneFunctionInterface {
                        await step(.preparingPortraits)
                        do {
                            let units = try await Self.prepareWhereItRuns(
                                compiled, item: item, of: pack, order: ModelChips.order(params, key: "portraitChips"),
                                whenQuiet: whenQuiet) { PortraitPass.configuration(units: $0) }
                            params[Self.foundPortraitUnits] = Double(units.rawValue)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // The drawer itself works: this version draws without the portrait function here,
                            // rather than trying for a minute at every photo of a person.
                            params[PortraitPass.failed] = 1
                            DiagnosticLog.write("installed without portraits: \(DiagnosticLog.describe(error))")
                            DiagnosticReport.failed("portrait")
                        }
                    }
                }
            } catch {
                // Too little memory says nothing about the compiled model; anything else compiles it afresh next time.
                if case InstallError.notEnoughMemory = error {} else { try? FileManager.default.removeItem(at: target) }
                throw error
            }
            pack.params = params
        }
        var root = self.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)

        try commit(pack)
        DiagnosticLog.write("installed \(pack.id)-\(pack.version)")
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
                // Compiled already and still to be prepared: its download is there too.
                let download = root.appendingPathComponent(".download-\(name)-\(version.lastPathComponent.dropFirst())")
                if manager.fileExists(atPath: download.path) { continue }
                try? manager.removeItem(at: version)
            }
        }
    }

    /// A large model is loaded only when this iPhone can spare the memory. The tiled one-step drawer (animeturbo v2,
    /// 665 MB) measured 0.53 GB at its peak on a Mac (CPU and GPU; Neural Engine memory is not visible there, and
    /// palettised weights may unpack to about 1.9 GB on it), so 4x the download leaves a wide margin. Version 3 is
    /// larger only by its portrait weights, and one function is loaded at a time: it needs no more than version 2.
    /// A pack can bring its own measured need (`minimumFreeMB`).
    private static func makeRoom(for pack: ModelManifest.Pack) throws {
        LoadedModels.releaseAll()
        // 0 where iOS sets no limit, such as the simulator.
        let available = Int64(os_proc_available_memory())
        if available > 0, available < roomNeeded(for: pack) { throw InstallError.notEnoughMemory }
    }

    static func roomNeeded(for pack: ModelManifest.Pack) -> Int64 {
        let usual = min(pack.size * 4, 2_660_000_000)
        return Int64((pack.params ?? [:]).number("minimumFreeMB", Double(usual) / 1_000_000, in: 0 ... 16_000) * 1_000_000)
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

    /// Kept with the installed pack: the chips each function was found to run on (MLComputeUnits' number).
    static let foundUnits = "foundChips"
    static let foundPortraitUnits = "foundPortraitChips"

    /// Prepares with the first chips of `order`, and with the next when Core ML cannot build the model for those.
    /// Returns the ones that worked.
    private static func prepareWhereItRuns(_ compiled: URL, item: ModelPack.Item, of pack: ModelManifest.Pack, order: [MLComputeUnits],
                                           whenQuiet: @Sendable () async throws -> Void,
                                           configuration: @escaping @Sendable (MLComputeUnits) -> MLModelConfiguration) async throws -> MLComputeUnits {
        var problems: [String] = []
        for units in order {
            do {
                try await prepare(compiled, item: item, of: pack, whenQuiet: whenQuiet) { configuration(units) }
                return units
            } catch InstallError.unusable(let problem) {
                problems.append("chips \(units.rawValue): \(problem)")
                DiagnosticLog.write(problems[problems.count - 1])
            }
        }
        throw InstallError.unusable(problems.joined(separator: "\n"))
    }

    /// One preparation step: when the app is quiet, alone, and with room for it. iOS stops the drawing hardware when
    /// the person leaves the app, which says nothing about the model: the step is then done again when they are back.
    private static func prepare(_ compiled: URL, item: ModelPack.Item, of pack: ModelManifest.Pack,
                                whenQuiet: @Sendable () async throws -> Void,
                                configuration: @escaping @Sendable () -> MLModelConfiguration) async throws {
        var interruptions = 0
        while true {
            try await whenQuiet()
            let away = Away()
            do {
                return try await ModelGate.shared.run {
                    try makeRoom(for: pack)
                    // If iOS closes the app during this, the version is not tried again (ModelTrial).
                    let trial = ModelTrial.Watch(pack.id, pack.version)
                    defer { trial.stop() }
                    let settings = configuration()
                    var name = item.file
                    if #available(iOS 18.0, *), let function = settings.functionName { name += "#" + function }
                    let start = Date()
                    DiagnosticLog.write("preparing \(name) units \(settings.computeUnits.rawValue), \(os_proc_available_memory() / 1_000_000) MB free")
                    try prepare(compiled, item: item, configuration: settings)
                    DiagnosticLog.write("prepared \(name) in \(Int(Date().timeIntervalSince(start))) s, \(os_proc_available_memory() / 1_000_000) MB free")
                }
            } catch let error as InstallError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                interruptions += 1
                if away.happened, interruptions < 5 { continue }
                throw InstallError.unusable(DiagnosticLog.describe(error))
            }
        }
    }

    /// Whether the person left the app since this was made.
    private final class Away: @unchecked Sendable {
        private let lock = NSLock()
        private var left = false
        private var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                              object: nil, queue: nil) { [weak self] _ in
                self?.lock.withLock { self?.left = true }
            }
        }

        deinit { observer.map(NotificationCenter.default.removeObserver) }

        var happened: Bool { lock.withLock { left } }
    }

    /// Checks a large model and draws one blank picture with it. The first load and the first drawing prepare a model
    /// for this iPhone's hardware, which takes up to a minute. iOS keeps the result for the place the file is at, so
    /// this happens in its final folder and with the settings the drawing uses: under 正在安装, not in the first photo.
    private static func prepare(_ compiled: URL, item: ModelPack.Item, configuration: MLModelConfiguration) throws {
        try autoreleasepool {
            let model = try check(compiled, item: item, configuration: configuration)
            var blank: [String: MLFeatureValue] = [:]
            for (name, input) in model.modelDescription.inputDescriptionsByName {
                if name == PortraitPass.input, let value = try PortraitPass.value(false, for: model) {
                    blank[name] = value
                    continue
                }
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

    /// What was being prepared when the app was closed on screen; asked before `broken`, which forgets it.
    static func running(defaults: UserDefaults = .standard) -> String? { defaults.string(forKey: runningKey) }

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
