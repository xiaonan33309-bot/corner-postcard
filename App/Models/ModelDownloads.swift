import Foundation
import UIKit
import UserNotifications

/// Fetches model files with the system's background transfer service: it goes on with the screen locked, in
/// another app, and after iOS has closed this one. Files are fetched in pieces that are kept on disk, so a
/// download that was interrupted (no network, the app swiped away, paused) goes on with the pieces still missing.
final class ModelDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let sessionIdentifier = "dev.streetroam.walk.models"
    static let shared: ModelDownloads = {
        let configuration = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        // The person asked for it: now, not when iOS finds it convenient.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpMaximumConnectionsPerHost = 3
        return ModelDownloads(root: ModelLibrary.shared.root, configuration: configuration)
    }()

    enum Failure: Error { case badResponse }

    /// One file of a pack, on its way to `folder` (a folder inside the models' folder).
    struct Item: Sendable, Equatable {
        let folder: String
        let url: URL
        let size: Int64
        let sha256: String
    }

    /// What a transfer brings. Travels with it as its description, to be understood after a relaunch.
    private struct Piece: Codable, Hashable {
        let folder: String
        let sha256: String
        let index: Int
        let start: Int64
        let length: Int64
        let fileSize: Int64

        var name: String { ".piece-\(sha256)-\(index)" }
        var description: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

        init(item: Item, index: Int, start: Int64, length: Int64) {
            folder = item.folder
            sha256 = item.sha256
            self.index = index
            self.start = start
            self.length = length
            fileSize = item.size
        }

        init?(_ task: URLSessionTask) {
            guard let text = task.taskDescription,
                  let piece = try? JSONDecoder().decode(Piece.self, from: Data(text.utf8)) else { return nil }
            self = piece
        }
    }

    private struct Waiter {
        var continuation: CheckedContinuation<Void, Error>
        /// Pieces still to come, with the address of their file.
        var missing: [Piece: URL]
        var tasks: [Piece: Int] = [:]
        var arriving: [Piece: Int64] = [:]
        /// Bytes that are on disk.
        var kept: Int64
        var progress: @Sendable (Int64) -> Void
    }

    private let root: URL
    private let pieceSize: Int64
    private var session: URLSession!
    private let lock = NSLock()
    private var waiter: Waiter?
    private var cellular = true
    /// Set by a transfer that ended well for the system but not for us, until its completion arrives.
    private var rejected: Set<Int> = []
    private var allEventsHandled: (@Sendable () -> Void)?

    init(root: URL, configuration: URLSessionConfiguration, pieceSize: Int64 = 16 << 20) {
        self.root = root
        self.pieceSize = pieceSize
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: Fetching

    /// Returns once every piece of `items` is on disk; `progress` gets the bytes that have arrived so far, those
    /// of earlier tries included. Throws when a transfer fails (the others go on) and when the task is cancelled
    /// (all of them stop). What arrived stays. Without `cellular` the system waits for Wi-Fi.
    func fetch(_ items: [Item], cellular: Bool = true, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try Task.checkCancellation()
        for item in items {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(item.folder), withIntermediateDirectories: true)
        }
        lock.withLock { self.cellular = cellular }
        try await withTaskCancellationHandler {
            // Transfers of an earlier launch that are still running.
            let running = await session.allTasks
            try await withCheckedThrowingContinuation { continuation in
                begin(items, running: running, continuation: continuation, progress: progress)
            }
        } onCancel: {
            stop()
        }
    }

    private func begin(_ items: [Item], running: [URLSessionTask], continuation: CheckedContinuation<Void, Error>,
                       progress: @escaping @Sendable (Int64) -> Void) {
        lock.lock()
        if Task.isCancelled {
            lock.unlock()
            return continuation.resume(throwing: CancellationError())
        }
        var missing: [Piece: URL] = [:]
        for item in items {
            for piece in pieces(item) where !isKept(piece) { missing[piece] = item.url }
        }
        let kept = items.reduce(0) { $0 + keptBytes($1) }
        guard !missing.isEmpty else {
            lock.unlock()
            progress(kept)
            return continuation.resume()
        }
        var waiter = Waiter(continuation: continuation, missing: missing, kept: kept, progress: progress)
        for task in running where task.state == .running || task.state == .suspended {
            if let piece = Piece(task), missing[piece] != nil, waiter.tasks[piece] == nil,
               task.originalRequest?.allowsCellularAccess != !cellular {
                waiter.tasks[piece] = task.taskIdentifier
            } else {
                task.cancel()
            }
        }
        let left = missing.keys.filter { waiter.tasks[$0] == nil }.sorted { ($0.sha256, $0.index) < ($1.sha256, $1.index) }
        let started = left.map { piece in
            let task = task(for: piece, from: missing[piece]!)
            waiter.tasks[piece] = task.taskIdentifier
            return task
        }
        self.waiter = waiter
        lock.unlock()
        progress(kept)
        started.forEach { $0.resume() }
    }

    private func task(for piece: Piece, from url: URL) -> URLSessionDownloadTask {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        // Byte positions must be those of the file itself.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.allowsCellularAccess = cellular
        request.allowsExpensiveNetworkAccess = cellular
        if piece.length < piece.fileSize {
            request.setValue("bytes=\(piece.start)-\(piece.start + piece.length - 1)", forHTTPHeaderField: "Range")
        }
        let task = session.downloadTask(with: request)
        task.taskDescription = piece.description
        task.countOfBytesClientExpectsToReceive = piece.length
        return task
    }

    /// Stops every transfer; what arrived stays.
    func stop() {
        lock.lock()
        let waiter = waiter
        self.waiter = nil
        lock.unlock()
        session.getAllTasks { $0.forEach { $0.cancel() } }
        waiter?.continuation.resume(throwing: CancellationError())
    }

    // MARK: Pieces on disk

    /// The pieces put together so far.
    private func assembled(_ folder: String, _ sha256: String) -> URL {
        root.appendingPathComponent(folder).appendingPathComponent(".whole-" + sha256)
    }

    private func pieces(_ item: Item) -> [Piece] {
        stride(from: 0, to: max(item.size, 1), by: Int64.Stride(pieceSize)).enumerated().map { index, start in
            Piece(item: item, index: index, start: start, length: min(pieceSize, item.size - start))
        }
    }

    private func isKept(_ piece: Piece) -> Bool {
        Self.bytes(at: root.appendingPathComponent(piece.folder).appendingPathComponent(piece.name)) == piece.length
            || Self.bytes(at: assembled(piece.folder, piece.sha256)) >= piece.start + piece.length
    }

    /// How much of `item` is on this iPhone already.
    func keptBytes(_ item: Item) -> Int64 {
        pieces(item).filter(isKept).reduce(0) { $0 + $1.length }
    }

    static func bytes(at url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// Puts the pieces of `item` together and returns the file. Each piece goes as soon as it is in, so a large model
    /// needs no second copy; stopped halfway, the next call goes on.
    func assemble(_ item: Item) throws -> URL {
        let whole = assembled(item.folder, item.sha256)
        if !FileManager.default.fileExists(atPath: whole.path) { try Data().write(to: whole) }
        let handle = try FileHandle(forUpdating: whole)
        defer { try? handle.close() }
        for piece in pieces(item) { try autoreleasepool {
            let part = root.appendingPathComponent(piece.folder).appendingPathComponent(piece.name)
            if Int64(try handle.seekToEnd()) < piece.start + piece.length {
                try handle.truncate(atOffset: UInt64(piece.start))
                try handle.write(contentsOf: Data(contentsOf: part, options: .alwaysMapped))
                try handle.synchronize()
            }
            try? FileManager.default.removeItem(at: part)
        } }
        return whole
    }

    // MARK: Transfers

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let piece = Piece(downloadTask) else { return }
        // 200: the whole file, from a server that does not serve pieces; right only when it is one piece.
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        let place = root.appendingPathComponent(piece.folder).appendingPathComponent(piece.name)
        lock.lock()
        defer { lock.unlock() }
        guard status == 206 || (status == 200 && piece.length == piece.fileSize), Self.bytes(at: location) == piece.length else {
            rejected.insert(downloadTask.taskIdentifier)
            return
        }
        try? FileManager.default.removeItem(at: place)
        do {
            try FileManager.default.moveItem(at: location, to: place)
        } catch {
            rejected.insert(downloadTask.taskIdentifier)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let piece = Piece(downloadTask) else { return }
        lock.lock()
        guard waiter?.missing[piece] != nil else { return lock.unlock() }
        waiter?.arriving[piece] = min(totalBytesWritten, piece.length)
        let (sum, progress) = (arrived, waiter?.progress)
        lock.unlock()
        progress?(sum)
    }

    /// Call with the lock held.
    private var arrived: Int64 {
        guard let waiter else { return 0 }
        return waiter.arriving.values.reduce(waiter.kept, +)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let piece = Piece(task) else { return }
        lock.lock()
        let wasRejected = rejected.remove(task.taskIdentifier) != nil
        // Another transfer brings this piece, or nobody waits for it.
        guard let current = waiter, let url = current.missing[piece], current.tasks[piece] == task.taskIdentifier else {
            return lock.unlock()
        }
        waiter?.arriving[piece] = nil
        if error == nil, !wasRejected {
            waiter?.missing[piece] = nil
            waiter?.kept += piece.length
            let (sum, progress) = (arrived, current.progress)
            let done = waiter?.missing.isEmpty == true
            if done { waiter = nil }
            lock.unlock()
            progress(done ? current.kept + piece.length : sum)
            if done { current.continuation.resume() }
        } else if (error as? URLError)?.code == .cancelled {
            // Stopped by the system when the app was swiped away, not by the person: once more.
            let again = self.task(for: piece, from: url)
            waiter?.tasks[piece] = again.taskIdentifier
            lock.unlock()
            again.resume()
        } else {
            waiter = nil
            lock.unlock()
            current.continuation.resume(throwing: error ?? Failure.badResponse)
        }
    }

    // MARK: Woken in the background

    /// iOS woke the app because the transfers are done; `handler` tells it that they have been put away.
    func handleEvents(then handler: @escaping @Sendable () -> Void) {
        lock.lock()
        allEventsHandled = handler
        lock.unlock()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let handler = allEventsHandled
        allEventsHandled = nil
        lock.unlock()
        if let handler { DispatchQueue.main.async(execute: handler) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// A model update's notice also comes down from the top while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ModelDownloads.sessionIdentifier else { return completionHandler() }
        nonisolated(unsafe) let done = completionHandler
        ModelDownloads.shared.handleEvents { done() }
    }
}
