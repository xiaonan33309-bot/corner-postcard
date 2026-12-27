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
                         map: SharedMapModel(service: PreviewMapService(directory: folder), defaults: defaults),
                         updater: Self.launchUpdater(defaults: defaults))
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
        #if DEBUG
        // Check-ins in other places: -map-test-own "35.68,139.76;37.79,-122.41"
        let places = UserDefaults.standard.string(forKey: "map-test-own")?.split(separator: ";") ?? []
        for (index, place) in places.enumerated() {
            let numbers = place.split(separator: ",").compactMap { Double($0) }
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            }
            guard numbers.count == 2, let art = picture.cgImage else { continue }
            _ = try? model.store.add(art: art, date: Date(timeIntervalSinceNow: Double(index - places.count) * 86_400),
                                     location: GeoPoint(latitude: numbers[0], longitude: numbers[1]))
        }
        #endif
        // The first drawing fails, to walk through what the person sees then.
        if ProcessInfo.processInfo.arguments.contains("-fail-first-drawing") { model.renderer = FailsOnce(next: model.renderer) }
        return model
    }

    /// The screens of a model update, without a download.
    @MainActor
    private static func launchUpdater(defaults: UserDefaults) -> ModelUpdater {
        let updater = ModelUpdater(defaults: defaults)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-model-updating") {
            updater.stage(.downloading(received: 300_000_000, total: 698_200_000), notice: .downloaded)
        } else if arguments.contains("-model-installing") {
            updater.stage(.installing(step: 2, of: 4), notice: .installed)
        } else if arguments.contains("-model-offer") {
            let file = ModelManifest.File(path: "AnimeTurbo.mlpackage/weight.bin", url: "", size: 698_200_000, sha256: "")
            let pack = ModelManifest.Pack(id: "animeturbo", version: 99, interface: 2, minAppBuild: nil, notes: nil, params: nil, files: [file])
            updater.stage(.offering([ModelUpdate(pack: pack, current: 0)]))
        }
        #endif
        return updater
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
