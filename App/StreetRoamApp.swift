import SwiftUI

@main
struct CornerPostcardApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Before any model loads: drop downloaded versions that are no longer in use.
        ModelLibrary.shared.removeUnused()
    }

    var body: some Scene {
        WindowGroup {
            if Self.isUITest {
                let folder = Self.testFolder
                let defaults = Self.testDefaults
                RootView(model: Self.launchModel(folder: folder, defaults: defaults), checksForModels: false,
                         travellers: TravellerStore(defaults: defaults, usesSystemStores: false),
                         map: SharedMapModel(service: PreviewMapService(directory: folder), defaults: defaults))
            } else {
                RootView()
            }
        }
    }

    private static let testFolder = FileManager.default.temporaryDirectory.appendingPathComponent("UITests-" + UUID().uuidString)
    private static let testDefaults = UserDefaults(suiteName: "ui-tests-" + UUID().uuidString) ?? .standard

    private static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-corner-postcard-ui-tests") }

    /// UI tests start from an empty album, no traveller card and an empty map in a temporary folder.
    @MainActor
    private static func launchModel(folder: URL, defaults: UserDefaults) -> AppModel {
        let model = AppModel(store: PostcardStore(directory: folder.appendingPathComponent("Postcards")),
                             signature: SignatureStore(defaults: defaults, directory: folder))
        // The first drawing fails, to walk through what the person sees then.
        if ProcessInfo.processInfo.arguments.contains("-fail-first-drawing") { model.renderer = FailsOnce(next: model.renderer) }
        return model
    }

    private actor FailsOnce: AnimeRendering {
        nonisolated let identifier = "fails-once"
        private let next: any AnimeRendering
        private var failed = false
        init(next: any AnimeRendering) { self.next = next }

        func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
            guard failed else {
                failed = true
                throw BundledStudentRenderer.RenderError.failed
            }
            return try await next.render(image, progress: progress)
        }
    }
}
