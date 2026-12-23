import CloudKit
import Foundation
import os

/// A short technical log of model updates and drawings, kept on this iPhone: which step ran, how long it took and
/// what iOS answered when it failed. Never photos, postcards, words, names or places. Each step is written down
/// before it starts, so that a step that closed the app is the last line.
enum DiagnosticLog {
    private static let limit = 48_000
    private static let queue = DispatchQueue(label: "diagnostic-log")
    private static let system = Logger(subsystem: "dev.streetroam.walk", category: "models")

    static let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("corner-postcard-log.txt")
    }()

    static func write(_ line: String, to file: URL = file) {
        let line = clean(line)
        system.notice("\(line, privacy: .public)")
        let entry = Date().formatted(.iso8601) + " " + line + "\n"
        queue.sync {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = (try? String(contentsOf: file, encoding: .utf8)) ?? header
            text += entry
            // The newest lines are the ones that matter.
            if text.utf8.count > limit { text = header + text.suffix(limit / 2).drop { $0 != "\n" }.dropFirst() }
            try? text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static func text(of file: URL = file) -> String? {
        queue.sync { try? String(contentsOf: file, encoding: .utf8) }
    }

    static func describe(_ error: Error) -> String {
        if case ModelLibrary.InstallError.unusable(let words) = error { return words }
        if error is ModelLibrary.InstallError || error is ModelUpdater.DownloadError { return String(describing: error) }
        var words: [String] = []
        var next: NSError? = error as NSError
        while let cause = next, words.count < 4 {
            words.append("\(cause.domain) \(cause.code): \(cause.localizedDescription)")
            next = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return clean(words.joined(separator: " <- "))
    }

    /// File names in an error can hold this app's folder on the iPhone.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~").replacingOccurrences(of: "\n", with: " / ")
    }

    /// For example `iPhone16,2`: the kind of iPhone, the same for everyone who has one.
    static let device: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    static var app: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }

    static var iOS: String { ProcessInfo.processInfo.operatingSystemVersionString }

    private static var header: String { "Corner Postcard \(app), \(device), iOS \(iOS)\n" }
}

/// Sends the log to the developer after a failure: to the app's own CloudKit database (record type `Diagnostic`, which
/// only its sender and the developer can read). Kept until it could be sent, and tried again at the next launch.
enum DiagnosticReport {
    private static let waitingKey = "diagnostics.waiting"

    /// TestFlight builds only, until the privacy policy and the App Store privacy answers name this log.
    static var isAllowed: Bool { ModelUpdatePlanner.isTestFlight }

    static func failed(_ kind: String, defaults: UserDefaults = .standard) {
        guard isAllowed else { return }
        defaults.set(kind, forKey: waitingKey)
        Task.detached(priority: .utility) { await sendWaiting() }
    }

    static func sendWaiting(defaults: UserDefaults = .standard) async {
        guard isAllowed, let kind = defaults.string(forKey: waitingKey), let log = DiagnosticLog.text(),
              let identifier = Bundle.main.object(forInfoDictionaryKey: "SharedMapContainer") as? String, !identifier.isEmpty,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let container = CKContainer(identifier: identifier)
        guard (try? await container.accountStatus()) == .available else { return }
        let record = CKRecord(recordType: "Diagnostic")
        record["kind"] = kind
        record["app"] = DiagnosticLog.app
        record["device"] = DiagnosticLog.device
        record["system"] = DiagnosticLog.iOS
        record["log"] = String(log.suffix(20_000))
        guard (try? await container.publicCloudDatabase.save(record)) != nil else { return }
        defaults.removeObject(forKey: waitingKey)
    }
}
