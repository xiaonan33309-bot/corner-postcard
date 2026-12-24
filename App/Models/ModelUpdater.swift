import CryptoKit
import Foundation
import Network
import os
import UIKit

/// Time iOS gives the app to finish something after the person has left it, about half a minute.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Checks for newer models when the app opens and, when the person agrees, downloads, verifies and installs
/// them. Only the manifest and the model files are fetched; nothing about the person or their photos is sent.
@MainActor
final class ModelUpdater: ObservableObject {
    enum State: Equatable {
        case idle
        /// Newer models are ready to download; shown as a prompt on the album.
        case offering([ModelUpdate])
        case downloading(received: Int64, total: Int64)
        /// The step under way, out of `of`.
        case installing(step: Int, of: Int)
        case finished
        case failed(String)
    }

    /// The published manifest: the `manifest.json` asset of the newest release of the public support repository.
    static let defaultManifestURL = URL(string: "https://github.com/xiaonan33309-bot/streetroam-support/releases/latest/download/manifest.json")!

    @Published private(set) var state: State = .idle
    @Published private(set) var checking = false
    /// The download waits: for any network, or for Wi-Fi when the person has not agreed to use mobile data.
    enum Waiting { case network, wifi }
    @Published private(set) var waiting: Waiting?
    /// Connected through mobile data or a personal hotspot.
    @Published private(set) var isExpensive = false
    /// The person looked for new models and there were none.
    @Published private(set) var lookedUp = false

    let library: ModelLibrary
    private let manifestURL: URL
    private let session: URLSession
    private let appBuild: Int
    private var lastCheck: Date?
    /// Least time between two looks by itself. Short, because the app can stay in memory for days, and a model
    /// published meanwhile should show the next time it is opened; the manifest is only a few kilobytes.
    private let checkInterval: TimeInterval
    /// Versions not to offer by themselves until a date: a week after 稍后, never again after the person deleted
    /// one. Looking for new models in 我的 always offers them.
    private var postponed: [String: Date] {
        get { (defaults.dictionary(forKey: Self.postponedKey) as? [String: Date]) ?? [:] }
        set { defaults.set(newValue, forKey: Self.postponedKey) }
    }
    private static let postponedKey = "models.postponed"
    private static let cellularKey = "models.cellular"
    private let network = NWPathMonitor()
    private var isOnline = true
    private let defaults: UserDefaults
    private let downloads: ModelDownloads
    /// Versions that closed the app on this iPhone while they were installed: never offered again.
    private let broken: Set<String>
    /// Downloads the person started and that have not ended yet: they go on when the app is opened again.
    private var unfinished: [ModelManifest.Pack] {
        get { defaults.data(forKey: Self.unfinishedKey).flatMap { try? JSONDecoder().decode([ModelManifest.Pack].self, from: $0) } ?? [] }
        set {
            if newValue.isEmpty { return defaults.removeObject(forKey: Self.unfinishedKey) }
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.unfinishedKey)
        }
    }
    private static let unfinishedKey = "models.unfinished"
    /// What a failed download was fetching, for 重试.
    private var interrupted: [ModelUpdate] = []
    /// The last download stopped because of the connection, not because of the files or the storage.
    private var lostConnection = false
    private var work: Task<Void, Never>?
    /// Something to tell the person inside the app, when iOS may not show notifications.
    @Published private(set) var notice: UpdateNotice?
    /// What went wrong the last time, in technical words: for the log, and small on the card of a TestFlight build.
    @Published private(set) var failureDetail: String?
    /// Whether the person is doing something a notice or the preparation of a model must not disturb (the camera, a
    /// drawing). Set by RootView.
    var isBusy: () -> Bool = { false }
    /// Asks once whether notifications may be shown.
    var askPermission: () -> Void = UpdateNotice.askPermission
    /// How often the installation of a version was begun without coming to an end: it goes on by itself only so often.
    private var installs: [String: Int] {
        get { (defaults.dictionary(forKey: Self.installsKey) as? [String: Int]) ?? [:] }
        set { defaults.set(newValue, forKey: Self.installsKey) }
    }
    private static let installsKey = "models.installs"
    static let maxInstalls = 3

    /// The card on the map: only for a question or a failure the person has to know about. A lost connection goes on
    /// by itself, and the rest is under 设置与帮助.
    var needsAnswer: Bool {
        switch state {
        case .offering: return true
        case .failed: return !lostConnection
        default: return false
        }
    }

    init(library: ModelLibrary = .shared, manifestURL: URL = ModelUpdater.defaultManifestURL,
         session: URLSession? = nil, appBuild: Int? = nil, defaults: UserDefaults = .standard,
         downloads: ModelDownloads = .shared, checkInterval: TimeInterval = 15 * 60) {
        self.downloads = downloads
        self.checkInterval = checkInterval
        self.defaults = defaults
        let wasTrying = ModelTrial.running(defaults: defaults)
        broken = ModelTrial.broken(defaults: defaults)
        if let wasTrying {
            DiagnosticLog.write("the app was closed while preparing \(wasTrying)")
            DiagnosticReport.failed("closed")
        }
        self.library = library
        self.manifestURL = manifestURL
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
        self.appBuild = appBuild ?? Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        network.pathUpdateHandler = { [weak self] path in
            let (online, expensive) = (path.status == .satisfied, path.isExpensive)
            Task { @MainActor in self?.networkChanged(online: online, expensive: expensive) }
        }
        network.start(queue: DispatchQueue(label: "models.network"))
    }

    deinit { network.cancel() }

    private func networkChanged(online: Bool, expensive: Bool) {
        isOnline = online
        if isExpensive != expensive { isExpensive = expensive }
        let now: Waiting? = !online ? .network : expensive && !defaults.bool(forKey: Self.cellularKey) ? .wifi : nil
        if waiting != now { waiting = now }
        if online { resumeUnfinished() }
    }

    var totalSize: Int64 {
        guard case .offering(let updates) = state else { return 0 }
        return updates.reduce(0) { $0 + $1.pack.size }
    }

    /// What earlier, interrupted downloads of the offered models already brought to this iPhone.
    var savedSize: Int64 {
        guard case .offering(let updates) = state else { return 0 }
        return saved(updates)
    }

    private func saved(_ updates: [ModelUpdate]) -> Int64 {
        updates.reduce(0) { sum, update in
            if library.installedModels.packs[update.pack.id]?.version == update.pack.version { return sum + update.pack.size }
            return items(update, only: { _ in true }).reduce(sum) { sum, entry in
                let ready = ModelDownloads.bytes(at: staging(update).appendingPathComponent(entry.file.path)) == entry.file.size
                return sum + (ready ? entry.file.size : downloads.keptBytes(entry.item))
            }
        }
    }

    /// Looks for newer models, at most once every `checkInterval`; quietly does nothing when offline.
    func check(force: Bool = false) {
        guard !checking, state == .idle || isFailed else { return }
        if !force, let lastCheck, Date().timeIntervalSince(lastCheck) < checkInterval { return }
        checking = true
        lookedUp = false
        Task {
            defer { checking = false }
            var request = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let fetched = try? await session.data(for: request),
                  (fetched.1 as? HTTPURLResponse)?.statusCode == 200,
                  case let (data, response) = fetched,
                  let manifest = try? ModelManifest.decode(data) else {
                if force { state = .failed(String(localized: "连不上网络，稍后再试。")) }
                return
            }
            lastCheck = Date()
            library.use(ModelUpdatePlanner.settings(in: manifest, appBuild: appBuild))
            let updates = ModelUpdatePlanner.updates(in: manifest, installed: library.installedModels, appBuild: appBuild)
                .filter { !broken.contains(key($0)) }
                .filter { force || (postponed[key($0)] ?? .distantPast) < Date() }
                .map { update -> ModelUpdate in
                    // Relative file URLs are resolved here, against the manifest's address after redirects.
                    var pack = update.pack
                    let base = response.url ?? manifestURL
                    pack.files = pack.files.map { file in
                        var file = file
                        file.url = URL(string: file.url, relativeTo: base)?.absoluteString ?? file.url
                        return file
                    }
                    return ModelUpdate(pack: pack, current: update.current)
                }
            if updates.isEmpty, force { lookedUp = true }
            guard !updates.isEmpty, state == .idle || isFailed else { return }
            state = .offering(updates)
        }
    }

    func postpone() {
        if case .offering(let updates) = state {
            for update in updates { postponed[key(update)] = Date().addingTimeInterval(7 * 86_400) }
        }
        state = .idle
    }

    /// Takes a downloaded model off this iPhone and does not offer the same version by itself again.
    func remove(_ packID: String) {
        guard let entry = library.installedModels.packs[packID] else { return }
        postponed["\(packID)-\(entry.version)"] = .distantFuture
        lookedUp = false
        library.remove(packID)
        if packID == ModelCatalog.animeTurbo.id { TurboGuard.forget() }
    }

    /// Goes on with a download that failed, from where it stopped.
    func retry() {
        guard isFailed, !interrupted.isEmpty else { return }
        for update in interrupted { installs[key(update)] = nil }
        state = .offering(interrupted)
        update()
    }

    var canRetry: Bool { isFailed && !interrupted.isEmpty }

    /// Everything 重试 needs is on this iPhone already.
    var keepsFiles: Bool { !interrupted.isEmpty && saved(interrupted) >= interrupted.reduce(0) { $0 + $1.pack.size } }

    /// An update the person agreed to and that has not ended: the map shows how far it is (ModelProgressChip).
    var isUnderWay: Bool {
        switch state {
        case .downloading, .installing: return true
        case .failed: return lostConnection
        default: return false
        }
    }

    /// The part that is done, 0 to 1, of the download or of the steps of the installation.
    var fraction: Double {
        switch state {
        case .downloading(let received, let total): return Double(received) / Double(max(total, 1))
        case .installing(let step, let count): return Double(step) / Double(max(count, 1))
        default: return 0
        }
    }

    /// How the update is going, for the map and the row under 设置与帮助.
    var progressText: String? {
        switch state {
        case .downloading(let received, let total):
            if waiting == .wifi { return String(localized: "等待 Wi-Fi") }
            if waiting == .network { return String(localized: "等待网络") }
            return (Double(received) / Double(max(total, 1))).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
        case .installing(let step, let count): return String(localized: "正在安装 \(step + 1)/\(count)")
        case .failed: return String(localized: "没有完成")
        case .offering: return String(localized: "可以更新")
        case .idle, .finished: return nil
        }
    }

    func dismiss() {
        if case .downloading = state { return }
        if case .installing = state { return }
        interrupted = []
        lostConnection = false
        state = .idle
    }

    /// Stops the download and keeps what arrived; 继续下载 goes on from there.
    func pause() {
        work?.cancel()
    }

    /// Back in the app: a download that was going on when the app was closed, or that lost its connection, goes on
    /// by itself.
    func resumeUnfinished() {
        if lostConnection {
            if isOnline { retry() }
            return
        }
        guard state == .idle else { return }
        let packs = unfinished
        guard !packs.isEmpty else { return }
        // Still newer than what is here, and still for this app.
        let updates = ModelUpdatePlanner.updates(in: ModelManifest(schema: ModelManifest.currentSchema, packs: packs),
                                                 installed: library.installedModels, appBuild: appBuild)
            .filter { !broken.contains(key($0)) && installs[key($0), default: 0] < Self.maxInstalls }
        guard !updates.isEmpty else {
            // Transfers of the app version before this one may still be running for it.
            downloads.stop()
            return unfinished = []
        }
        state = .offering(updates)
        update()
    }

    /// The person's answer to 更新: with `cellular` mobile data may be used, otherwise the download waits for Wi-Fi.
    func start(cellular: Bool) {
        defaults.set(cellular, forKey: Self.cellularKey)
        networkChanged(online: isOnline, expensive: isExpensive)
        askPermission()
        if case .offering(let updates) = state { for update in updates { installs[key(update)] = nil } }
        update()
    }

    /// Downloads every offered pack, checks each file's size and SHA-256, compiles and installs the models. The
    /// download goes on with the screen locked and in other apps, and after an interruption from where it stopped.
    private func update() {
        guard case .offering(let updates) = state else { return }
        let total = updates.reduce(0) { $0 + $1.pack.size }
        let saved = saved(updates)
        // The rest of the download, its compiled copy, and some room to spare.
        let needed = total * 2 - saved + 300_000_000
        lostConnection = false
        if let free = library.freeSpace, free < needed {
            interrupted = updates
            unfinished = []
            state = .failed(noRoom(needed))
            return
        }
        interrupted = []
        failureDetail = nil
        state = .downloading(received: saved, total: total)
        unfinished = updates.map(\.pack)
        work = Task {
            var tries = 0
            var reached = saved
            while true {
                do {
                    try await fetch(updates, total: total)
                    unfinished = []
                    for update in updates { installs[key(update)] = nil }
                    state = .finished
                    announce(.installed)
                    // Shown for a moment to someone looking at it, then ready to look for the next one.
                    try? await Task.sleep(for: .seconds(4))
                    if state == .finished { state = .idle }
                    return
                } catch is CancellationError {
                    unfinished = []
                    state = .offering(updates)
                    return
                } catch let error as URLError where [.cannotCreateFile, .cannotWriteToFile, .cannotMoveFile].contains(error.code) {
                    interrupted = updates
                    unfinished = []
                    state = .failed(noRoom(needed))
                    return
                } catch ModelLibrary.InstallError.notEnoughMemory {
                    // The files stay for 重试, when other apps may have left more room; not offered again for a week.
                    for update in updates { postponed[key(update)] = Date().addingTimeInterval(7 * 86_400) }
                    unfinished = []
                    interrupted = updates
                    failureDetail = "memory \(os_proc_available_memory() / 1_000_000) MB"
                    logFailure(updates)
                    state = .failed(ModelLibrary.InstallError.notEnoughMemory.localizedDescription)
                    return
                } catch let error as URLError where error.code != .cancelled && !Task.isCancelled {
                    // Only tries that bring nothing count, so a poor connection still gets there.
                    let now = self.saved(updates)
                    tries = now > reached ? 1 : tries + 1
                    reached = max(reached, now)
                    if tries > 6 {
                        lostConnection = true
                        interrupted = updates
                        state = .failed(String(localized: "网络断开了，已下载的部分会保留。"))
                        return
                    }
                    try? await Task.sleep(for: .seconds(tries * 3))
                } catch {
                    unfinished = []
                    if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                        state = .offering(updates)
                        return
                    }
                    interrupted = updates
                    failureDetail = DiagnosticLog.describe(error)
                    logFailure(updates)
                    state = .failed((error as? LocalizedError)?.errorDescription ?? String(localized: "模型更新失败，请稍后再试。"))
                    return
                }
            }
        }
    }

    /// Tells the person once, without getting in the way: not over the camera or a drawing.
    private func announce(_ notice: UpdateNotice) {
        // The download can end while the app is in the background, where iOS soon stops it again.
        let time = UIApplication.shared.beginBackgroundTask(withName: "model-notice")
        Task {
            defer { UIApplication.shared.endBackgroundTask(time) }
            while UIApplication.shared.applicationState != .background, isBusy() { try? await Task.sleep(for: .seconds(1)) }
            let inApp = UIApplication.shared.applicationState != .background
            if await !notice.post(inApp: inApp), inApp { self.notice = notice }
        }
    }

    func closeNotice() { notice = nil }

    /// Returns when a large model may be prepared: the app is open (the GPU and the Neural Engine are closed to an
    /// app in the background) and the person is neither at the camera nor waiting for a drawing.
    private func quietMoment() async throws {
        while UIApplication.shared.applicationState == .background || isBusy() { try await Task.sleep(for: .seconds(1)) }
    }

    private func logFailure(_ updates: [ModelUpdate]) {
        DiagnosticLog.write("update failed: \(updates.map(key).joined(separator: ", ")) \(failureDetail ?? "")")
        DiagnosticReport.failed("update")
    }

    private static func steps(_ updates: [ModelUpdate]) -> [(pack: String, step: ModelLibrary.InstallStep)] {
        updates.flatMap { update -> [(pack: String, step: ModelLibrary.InstallStep)] in
            ModelLibrary.InstallStep.allCases.filter { step in
                switch step {
                case .checking, .compiling: return true
                case .preparing: return (ModelCatalog.pack(update.pack.id)?.minimumMemory ?? 0) > 0
                case .preparingPortraits:
                    return (ModelCatalog.pack(update.pack.id)?.minimumMemory ?? 0) > 0
                        && PortraitPass.isAvailable(params: update.pack.params ?? [:])
                        && update.pack.interface != PortraitPass.oneFunctionInterface
                }
            }.map { (pack: update.pack.id, step: $0) }
        }
    }

    private func show(step: Int, of count: Int) {
        if case .installing = state { state = .installing(step: step, of: count) }
    }

    private func noRoom(_ needed: Int64) -> String {
        let room = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
        return String(localized: "存储空间不够，需要空出约 \(room)。")
    }

    private func staging(_ update: ModelUpdate) -> URL {
        library.root.appendingPathComponent(".download-\(update.pack.id)-\(update.pack.version)", isDirectory: true)
    }

    private func items(_ update: ModelUpdate, only include: (ModelManifest.File) -> Bool) -> [(file: ModelManifest.File, item: ModelDownloads.Item)] {
        update.pack.files.filter(include).compactMap { file in
            guard ModelUpdatePlanner.isSafe(file.path), let url = URL(string: file.url), url.scheme == "https" else { return nil }
            return (file, ModelDownloads.Item(folder: staging(update).lastPathComponent, url: url, size: file.size, sha256: file.sha256))
        }
    }

    private func fetch(_ updates: [ModelUpdate], total: Int64) async throws {
        // Those not installed before the connection was lost.
        let left = updates.filter { library.installedModels.packs[$0.pack.id]?.version != $0.pack.version }
        var wanted: [(update: ModelUpdate, files: [(file: ModelManifest.File, item: ModelDownloads.Item)])] = []
        for update in left {
            let folder = staging(update)
            var missing: Set<String> = []
            for file in update.pack.files {
                let whole = try await Self.isWhole(folder.appendingPathComponent(file.path), file)
                if !whole { missing.insert(file.path) }
            }
            let files = items(update) { missing.contains($0.path) }
            guard files.count == missing.count else { throw DownloadError.mismatch(update.pack.id) }
            wanted.append((update, files))
            // Leftovers are cleared by age (ModelLibrary.removeUnused): this one is in use.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        }
        let all = wanted.flatMap { $0.files.map(\.item) }
        let ready = total - all.reduce(0) { $0 + $1.size }
        // Everything is handed to the system at once: with the screen locked the app may not get to ask for more.
        do {
            try await downloads.fetch(all, cellular: defaults.bool(forKey: Self.cellularKey)) { [weak self] arrived in
                Task { @MainActor in
                    guard let self, case .downloading(let shown, _) = self.state, ready + arrived > shown else { return }
                    self.state = .downloading(received: min(total, ready + arrived), total: total)
                }
            }
        } catch is ModelDownloads.Failure {
            throw DownloadError.badResponse
        }
        try Task.checkCancellation()
        DiagnosticLog.write("files here: \(wanted.map { key($0.update) }.joined(separator: ", ")), \(all.count) fetched now")
        let steps = Self.steps(wanted.map(\.update))
        state = .installing(step: 0, of: steps.count)
        if !all.isEmpty { announce(.downloaded) }
        // Checking and compiling need only the processor: iOS gives the app a little time for them after the person
        // has left it. What is not done by then goes on when they are back.
        let background = BackgroundTime("model-install")
        defer { background.end() }
        // Closed in the middle, the installation goes on at the next launch, but not at every launch for ever.
        for (update, _) in wanted { installs[key(update), default: 0] += 1 }
        for (update, files) in wanted {
            let folder = staging(update)
            let begin = steps.firstIndex { $0.pack == update.pack.id } ?? 0
            show(step: begin, of: steps.count)
            for (file, item) in files { try await Self.put(item, to: folder.appendingPathComponent(file.path), as: file, from: downloads) }
            // If this fails the files stay (ModelLibrary.removeUnused clears them after a week): they are whole, so
            // 重试 only installs.
            try await library.install(update.pack, from: folder, step: { [weak self] step in
                await self?.show(step: begin + step.rawValue, of: steps.count)
            }, whenQuiet: { [weak self] in try await self?.quietMoment() })
            try? FileManager.default.removeItem(at: folder)
        }
    }

    #if DEBUG
    /// For looking at the update's screens without a download (-model-offer and -model-updating).
    func stage(_ state: State, notice: UpdateNotice? = nil) {
        self.state = state
        self.notice = notice
    }
    #endif

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private func key(_ update: ModelUpdate) -> String { "\(update.pack.id)-\(update.pack.version)" }

    enum DownloadError: LocalizedError {
        case badResponse, mismatch(String)
        var errorDescription: String? { String(localized: "模型下载不完整，请稍后再试。") }
    }

    /// Puts a downloaded file together, checks it and moves it to its place in the pack.
    nonisolated static func put(_ item: ModelDownloads.Item, to destination: URL, as file: ModelManifest.File,
                                from downloads: ModelDownloads) async throws {
        let manager = FileManager.default
        let whole = try downloads.assemble(item)
        guard try await isWhole(whole, file) else {
            try? manager.removeItem(at: whole)
            throw DownloadError.mismatch(file.path)
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: whole, to: destination)
    }

    nonisolated private static func isWhole(_ url: URL, _ file: ModelManifest.File) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return try size(of: url) == file.size && sha256(of: url) == file.sha256
    }

    nonisolated static func size(of url: URL) throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1)
    }

    /// Lowercase hex SHA-256, read in 1 MB pieces.
    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        // Each chunk is let go at once: left to the task's own pool, a 700 MB file would sit in memory whole.
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
