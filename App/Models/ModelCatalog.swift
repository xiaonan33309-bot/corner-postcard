import Foundation

/// A set of model files that are always updated together, such as the message encoder, decoder and vocabulary.
/// The app ships one version of every pack inside the bundle (the offline fallback); a newer version can be
/// downloaded later from the update manifest without a new App Store build.
struct ModelPack: Sendable, Equatable {
    /// One file of the pack, as the bundle and the manifest name it.
    struct Item: Sendable, Equatable {
        /// File name with its extension, such as `AnimeStudent.mlpackage` or `MessageVocab.json`.
        let file: String
        /// Feature names the app's code feeds and reads; a downloaded model must have all of them.
        var inputs: [String] = []
        var outputs: [String] = []

        /// Name without the extension, which is also the name of the compiled `.mlmodelc`.
        var name: String { (file as NSString).deletingPathExtension }
        var isModel: Bool { file.hasSuffix(".mlpackage") || file.hasSuffix(".mlmodel") }
        /// The name and extension the app reads it by: models are read compiled.
        var installedName: String { isModel ? name + ".mlmodelc" : file }
    }

    let id: String
    /// Version of the files inside this build. Raise it whenever a build bundles newer files, so an older
    /// download never replaces them.
    let bundledVersion: Int
    /// What the app's code expects of the files (feature names, shapes, preprocessing). Raise it when the code
    /// changes in a way older or newer files would not work with; the manifest says which interface each
    /// download needs, and the app only takes downloads for its own.
    let interface: Int
    let items: [Item]
    /// Least RAM, in bytes, an iPhone needs to run the pack; smaller iPhones are never offered the download.
    var minimumMemory: UInt64 = 0
    /// Offered in TestFlight builds only, until the manifest opens it to everyone with the parameter `appStore` = 1.
    var testersFirst = false
    /// The oldest iOS major version the pack's files load on (0: any the app supports). The tiled one-step drawer
    /// is exported for iOS 18, which keeps its palettised weights compressed in memory.
    var minimumSystem = 0
    /// Other interfaces the code can also drive, beside `interface`.
    var alsoAccepts: Set<Int> = []

    func accepts(_ interface: Int) -> Bool { interface == self.interface || alsoAccepts.contains(interface) }
}

enum ModelCatalog {
    /// The anime student that draws the photo (tools/anime-distill). Parameters: `topPad`, `workingLongEdge`,
    /// `darkLuma`, `targetLuma`, `minimumGamma` (see BundledStudentRenderer and DarkLift).
    static let anime = ModelPack(id: "anime", bundledVersion: 5, interface: 1, items: [
        .init(file: "AnimeStudent.mlpackage", inputs: ["photo"], outputs: ["anime"]),
    ])
    /// The one-step anime drawer (tools/anime-turbo: SD-Turbo + LoRA, pix2pix-turbo style, ~700 MB). Download
    /// only, for iPhones with 8 GB of RAM; it replaces the student there. Version 1 (interface 1) is out of use: its
    /// attention tables alone take 3 GB for one picture, on top of 1.9 GB of weights, so iOS closed the app while it
    /// was being installed. Interface 2 is for a model that has been measured (ios.yml, model_memory) to fit;
    /// its portraits are a second function. Interface 3 draws both with one function, told which by the input
    /// `portrait` (PortraitPass.input).
    static let animeTurbo = ModelPack(id: "animeturbo", bundledVersion: 0, interface: 2, items: [
        .init(file: "AnimeTurbo.mlpackage", inputs: ["photo"], outputs: ["anime"]),
    ], minimumMemory: 7 << 30, testersFirst: true, minimumSystem: 18, alsoAccepts: [3])
    /// A model of its own for faces, in place of the one-step drawer's portraits: it can then be updated without
    /// downloading the drawer again. Same inputs and outputs; none is published yet.
    static let animePortrait = ModelPack(id: "animeportrait", bundledVersion: 0, interface: 1, items: [
        .init(file: "AnimePortrait.mlpackage", inputs: ["photo"], outputs: ["anime"]),
    ], minimumMemory: 7 << 30, testersFirst: true, minimumSystem: 18)
    static let sharpen = ModelPack(id: "sharpen", bundledVersion: 1, interface: 1, items: [
        .init(file: "AnimeSharpen.mlpackage", inputs: ["anime"], outputs: ["sharp"]),
    ])
    /// Which window of the frame makes the best picture (ViewAdjustNet, trained round after round on Kaggle):
    /// AI 构图 follows it when there is no horizon, line or subject to frame by. Version 3 = training round 3.
    /// Interface 2: output "windows", a score for each of LearnedWindow.candidates (interface 1's "move"/"hold"
    /// model was never shipped).
    static let viewAdjust = ModelPack(id: "viewadjust", bundledVersion: 3, interface: 2, items: [
        .init(file: "ViewAdjustNet.mlpackage", inputs: ["image"], outputs: ["windows"]),
    ])
    static let message = ModelPack(id: "message", bundledVersion: 1, interface: 1, items: [
        .init(file: "MessageEncoder.mlpackage", inputs: ["image"], outputs: ["memory"]),
        .init(file: "MessageDecoder.mlpackage", inputs: ["memory", "tokens"], outputs: ["logits"]),
        .init(file: "MessageVocab.json"),
    ])

    /// Downloads that must not be used any more, as `pack-version`; what is left of them is deleted at launch.
    static let withdrawn: Set<String> = ["animeturbo-1"]

    static let all = [anime, animeTurbo, animePortrait, sharpen, viewAdjust, message]

    static func pack(_ id: String) -> ModelPack? { all.first { $0.id == id } }

    /// The pack that holds a file, by the name the app reads it by (`AnimeStudent`, `MessageVocab`).
    static func pack(holding name: String) -> (pack: ModelPack, item: ModelPack.Item)? {
        for pack in all {
            if let item = pack.items.first(where: { $0.name == name }) { return (pack, item) }
        }
        return nil
    }
}

/// The update manifest, a JSON file published next to the model files (ci/models/publish_models.py).
struct ModelManifest: Codable, Sendable, Equatable {
    var schema: Int
    var packs: [Pack]
    /// Numbers for models that iPhones have already, the ones inside the app included.
    var settings: [Settings]? = nil

    /// Changes the numbers of a pack without a new version of its files.
    struct Settings: Codable, Sendable, Equatable {
        var id: String
        /// Only for this version of the pack; any when left out.
        var version: Int?
        /// Oldest app build these numbers are for.
        var minAppBuild: Int?
        /// Only in TestFlight builds.
        var testersOnly: Bool?
        /// They replace the pack's own; `off` = 1 stops using the downloaded files.
        var params: [String: Double]
    }

    struct Pack: Codable, Sendable, Equatable {
        var id: String
        var version: Int
        var interface: Int
        /// Oldest app build (CFBundleVersion) that may take this version.
        var minAppBuild: Int?
        /// Shown in the update prompt, by language code (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `fr`, `de`, `es`, `it`, `pt-BR`, `pt-PT`).
        var notes: [String: String]?
        /// Tuning numbers the code reads for this pack, such as preprocessing constants.
        var params: [String: Double]?
        var files: [File]

        var size: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    struct File: Codable, Sendable, Equatable {
        /// Path inside the pack, starting with the item's file name: `AnimeStudent.mlpackage/Manifest.json`.
        var path: String
        /// Where to download it; relative URLs are resolved against the manifest's own URL.
        var url: String
        var size: Int64
        /// Lowercase hex SHA-256 of the file.
        var sha256: String
    }

    static let currentSchema = 1

    static func decode(_ data: Data) throws -> ModelManifest {
        try JSONDecoder().decode(ModelManifest.self, from: data)
    }
}

/// What has been downloaded and is in use, kept in `installed.json` beside the files.
struct InstalledModels: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        var version: Int
        var interface: Int
        var params: [String: Double]?
    }

    var packs: [String: Entry] = [:]
    /// The manifest's settings that are for this app, as they were last seen.
    var settings: [ModelManifest.Settings]? = nil

    /// The numbers for a pack: those of the download in use, then the settings sent for its version.
    func params(_ spec: ModelPack) -> [String: Double] {
        var params = ModelUpdatePlanner.usesDownload(spec, installed: self) ? packs[spec.id]?.params ?? [:] : [:]
        let version = ModelUpdatePlanner.currentVersion(of: spec, installed: self)
        for one in settings ?? [] where one.id == spec.id && (one.version ?? version) == version {
            params.merge(one.params) { $1 }
        }
        return params
    }
}

/// One pack the manifest offers that is newer than what this iPhone has.
struct ModelUpdate: Sendable, Equatable, Identifiable {
    let pack: ModelManifest.Pack
    let current: Int
    var id: String { pack.id }
}

enum ModelUpdatePlanner {
    /// Builds from TestFlight carry a sandbox receipt; App Store ones a real one.
    static let isTestFlight = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"

    /// Packs in the manifest that this app can use and that are newer than both the bundled and the downloaded
    /// version. A manifest from a newer schema, a pack the app does not know, another interface, a version for
    /// newer builds, a pack this iPhone has too little RAM for, one still being tried out in TestFlight, or a pack
    /// whose files do not match the app's list is skipped.
    static func updates(in manifest: ModelManifest, installed: InstalledModels, appBuild: Int,
                        memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                        testing: Bool = isTestFlight,
                        system: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> [ModelUpdate] {
        guard manifest.schema <= ModelManifest.currentSchema else { return [] }
        var best: [String: ModelManifest.Pack] = [:]
        for pack in manifest.packs {
            guard let spec = ModelCatalog.pack(pack.id), spec.accepts(pack.interface),
                  memory >= memoryNeeded(spec, params: pack.params ?? [:]),
                  system >= (pack.params ?? [:]).whole("minimumSystem", spec.minimumSystem, in: 0 ... 99), testing || !spec.testersFirst || pack.params?["appStore"] == 1,
                  (pack.minAppBuild ?? 0) <= appBuild, isValid(pack, for: spec) else { continue }
            if let other = best[pack.id], other.version >= pack.version { continue }
            best[pack.id] = pack
        }
        return ModelCatalog.all.compactMap { spec in
            guard let pack = best[spec.id] else { return nil }
            let current = currentVersion(of: spec, installed: installed)
            return pack.version > current ? ModelUpdate(pack: pack, current: current) : nil
        }
    }

    /// The RAM an iPhone needs for a pack, which a smaller or larger version can change (`minimumMemoryGB`; an iPhone
    /// reports a little less than it is sold with, so 5 stands for 6 GB and 7 for 8 GB).
    static func memoryNeeded(_ spec: ModelPack, params: [String: Double]) -> UInt64 {
        guard let wanted = params["minimumMemoryGB"], wanted.isFinite else { return spec.minimumMemory }
        return UInt64(max(3, min(64, wanted)) * 1_073_741_824)
    }

    /// The settings in a manifest that are for this app.
    static func settings(in manifest: ModelManifest, appBuild: Int, testing: Bool = isTestFlight) -> [ModelManifest.Settings] {
        guard manifest.schema <= ModelManifest.currentSchema else { return [] }
        return (manifest.settings ?? []).filter {
            ModelCatalog.pack($0.id) != nil && ($0.minAppBuild ?? 0) <= appBuild && (testing || $0.testersOnly != true)
        }
    }

    /// The version in use: the download when it is newer than the bundle and made for this interface.
    static func currentVersion(of spec: ModelPack, installed: InstalledModels) -> Int {
        guard let entry = installed.packs[spec.id], spec.accepts(entry.interface) else { return spec.bundledVersion }
        return max(spec.bundledVersion, entry.version)
    }

    /// Whether a downloaded entry should be used instead of the bundle.
    static func usesDownload(_ spec: ModelPack, installed: InstalledModels) -> Bool {
        guard let entry = installed.packs[spec.id] else { return false }
        return spec.accepts(entry.interface) && entry.version > spec.bundledVersion
    }

    /// Every file sits under one of the pack's items, has a safe relative path and a SHA-256, and every item
    /// has at least one file.
    static func isValid(_ pack: ModelManifest.Pack, for spec: ModelPack) -> Bool {
        guard !pack.files.isEmpty else { return false }
        var seen = Set<String>()
        for file in pack.files {
            guard isSafe(file.path), file.size >= 0, file.sha256.count == 64,
                  file.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
                  let top = file.path.split(separator: "/").first,
                  spec.items.contains(where: { $0.file == top }) else { return false }
            seen.insert(String(top))
        }
        return seen.count == spec.items.count
    }

    /// A relative path with no `..`, `.`, empty or hidden parts and no backslashes.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != ".." && part != "." && !part.hasPrefix(".")
        }
    }

    /// The text for the update prompt in the app's language. Chinese, Japanese and Korean fall back to
    /// Simplified Chinese, then English; the European languages fall back to English first.
    static func notes(_ pack: ModelManifest.Pack, language: String) -> String? {
        guard let notes = pack.notes, !notes.isEmpty else { return nil }
        let base = ModelUpdatePlanner.baseLanguage(language)
        let fallback = ["zh-Hans", "zh-Hant", "ja", "ko"].contains(base) ? ["zh-Hans", "en"] : ["en", "zh-Hans"]
        let candidates = [language, base] + fallback
        for key in candidates where notes[key] != nil { return notes[key] }
        return nil
    }

    static func baseLanguage(_ identifier: String) -> String {
        if identifier.hasPrefix("zh") {
            let lower = identifier.lowercased()
            return lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo")
                ? "zh-Hant" : "zh-Hans"
        }
        return String(identifier.split(separator: "-").first ?? Substring(identifier))
    }
}
