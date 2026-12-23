import CoreGraphics
import Foundation
import UIKit

/// Draws with the large downloaded model and falls back to the one inside the app when it fails, so a photo always
/// becomes a postcard. A version that closed the app while drawing, or failed twice, is not used again on this iPhone.
struct FallbackRenderer: AnimeRendering {
    let primary: any AnimeRendering
    let backup: any AnimeRendering
    let trial: TurboGuard

    var identifier: String { primary.identifier }

    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        guard !trial.isDisabled else { return try await backup.render(image, progress: progress) }
        trial.begin()
        do {
            let drawn = try await primary.render(image, progress: progress)
            trial.end(succeeded: true)
            return drawn
        } catch is CancellationError {
            trial.end(succeeded: nil)
            throw CancellationError()
        } catch {
            // In the background iOS stops the drawing hardware; that says nothing about the model.
            let away = await MainActor.run { UIApplication.shared.applicationState == .background }
            trial.end(succeeded: away ? nil : false)
            DiagnosticLog.write("drawing failed\(away ? " in the background" : ""): \(DiagnosticLog.describe(error))")
            if !away { DiagnosticReport.failed("drawing") }
            try Task.checkCancellation()
            // Its memory goes first: the smaller model must not fail for the same reason.
            LoadedModels.releaseAll()
            return try await backup.render(image, progress: progress)
        }
    }
}

/// Remembers how one version of the large model behaves on this iPhone.
final class TurboGuard: @unchecked Sendable {
    static let maxFailures = 2

    private let defaults: UserDefaults
    private let version: Int
    private let lock = NSLock()
    private var drawing = false
    private var observers: [NSObjectProtocol] = []

    private static let runningKey = "turbo.drawing"
    private static let failuresKey = "turbo.failures"
    private static let disabledKey = "turbo.disabled"

    init(version: Int, defaults: UserDefaults = .standard) {
        self.version = version
        self.defaults = defaults
        // Still marked from the last launch: the app was closed in the middle of a drawing on screen.
        if defaults.integer(forKey: Self.runningKey) == version, version > 0 {
            defaults.set(version, forKey: Self.disabledKey)
        }
        defaults.removeObject(forKey: Self.runningKey)
        // Only while the app is on screen: iOS closing it in the background is not the model's fault.
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
                self?.mark(false)
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                self?.mark(true)
            },
        ]
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var isDisabled: Bool { defaults.integer(forKey: Self.disabledKey) == version }

    func begin() {
        lock.withLock { drawing = true }
        mark(true)
    }

    /// `succeeded` nil: stopped for a reason that has nothing to do with the model.
    func end(succeeded: Bool?) {
        lock.withLock { drawing = false }
        defaults.removeObject(forKey: Self.runningKey)
        switch succeeded {
        case true: defaults.removeObject(forKey: Self.failuresKey)
        case false:
            let failures = defaults.integer(forKey: Self.failuresKey) + 1
            defaults.set(failures, forKey: Self.failuresKey)
            if failures >= Self.maxFailures {
                defaults.set(version, forKey: Self.disabledKey)
                defaults.removeObject(forKey: Self.failuresKey)
            }
        default: break
        }
    }

    /// The person downloaded the model again: it gets a new chance.
    static func forget(defaults: UserDefaults = .standard) {
        for key in [runningKey, failuresKey, disabledKey] { defaults.removeObject(forKey: key) }
    }

    private func mark(_ onScreen: Bool) {
        if onScreen, lock.withLock({ drawing }) {
            defaults.set(version, forKey: Self.runningKey)
        } else {
            defaults.removeObject(forKey: Self.runningKey)
        }
    }
}
