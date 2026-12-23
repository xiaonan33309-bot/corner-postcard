import SwiftUI
import UIKit

/// Pictures for the map, decoded at the size they are shown at: small ones for pins, larger ones for the popup.
/// Shared postcards are downloaded files or bundled samples drawn on their front; the person's own cards come from
/// the album. Large ones are let go again once newer ones come in, so a long album or a busy city never fills the
/// memory.
@MainActor
final class MapImages: ObservableObject {
    enum Size: Int {
        /// Pins and rows.
        case pin = 180
        /// The 收藏 row.
        case card = 520
        /// The popup, and sharing from it.
        case full = 1600

        /// How many are held at once (about 50 MB for each size).
        var limit: Int {
            switch self {
            case .pin: return 700
            case .card: return 60
            case .full: return 8
            }
        }
    }

    @Published private var entries: [String: UIImage] = [:]
    /// Pictures that could not be found: shown as missing instead of loading for ever.
    @Published private(set) var missing: Set<String> = []
    private var loading: Set<String> = []
    private var order: [Size: [String]] = [:]
    /// Gets a postcard again from the server when its picture is no longer on this phone.
    var refetch: ((String) async -> SharedPostcard?)?

    func image(for postcard: SharedPostcard, size: Size = .full) -> UIImage? {
        let key = "\(size.rawValue)-" + postcard.id
        if let image = entries[key] { return image }
        load(key, size: size) { [weak self] in await self?.picture(of: postcard, size: size) }
        return nil
    }

    func image(for card: Postcard, store: PostcardStore) -> UIImage? {
        let key = "own-" + card.artFile
        if let image = entries[key] { return image }
        load(key, size: .pin) { await store.thumbnail(for: card, longEdge: Size.pin.rawValue, cached: false) }
        return nil
    }

    func isMissing(_ postcard: SharedPostcard, size: Size) -> Bool { missing.contains("\(size.rawValue)-" + postcard.id) }

    /// Lets go of everything but the pins, when iOS runs low on memory.
    func releaseLarge() {
        for size in [Size.card, .full] {
            for key in order[size] ?? [] { entries[key] = nil }
            order[size] = nil
        }
    }

    /// Forgets a postcard's picture, after a new version of it was put up.
    func forget(_ id: String) {
        for size in [Size.pin, .card, .full] {
            let key = "\(size.rawValue)-" + id
            entries[key] = nil
            order[size]?.removeAll { $0 == key }
            missing.remove(key)
        }
    }

    private func load(_ key: String, size: Size, _ make: @escaping @MainActor () async -> UIImage?) {
        guard !loading.contains(key), !missing.contains(key) else { return }
        loading.insert(key)
        Task {
            let image = await make()
            loading.remove(key)
            guard let image else {
                missing.insert(key)
                return
            }
            entries[key] = image
            order[size, default: []].append(key)
            while let count = order[size]?.count, count > size.limit, let oldest = order[size]?.removeFirst() {
                entries[oldest] = nil
            }
        }
    }

    private func picture(of postcard: SharedPostcard, size: Size) async -> UIImage? {
        if let name = postcard.sampleName, let sample = SamplePostcard.all.first(where: { $0.id == name }) {
            guard let art = await Task.detached(priority: .utility, operation: { sample.art }).value else { return nil }
            let layout = PostcardLayout(rawValue: postcard.layout) ?? sample.layout
            return PostcardExporter.image(layout: layout, content: sample.content(art: art), width: CGFloat(min(1200, size.rawValue)))
        }
        if let url = SharedPictures.current(postcard), let image = await Self.decode(url, size) { return image }
        guard let fresh = await refetch?(postcard.id), let url = SharedPictures.current(fresh) else { return nil }
        return await Self.decode(url, size)
    }

    private static func decode(_ url: URL, _ size: Size) async -> UIImage? {
        await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (try? PhotoInput.uprightImage(from: data, longEdge: size.rawValue)).map { UIImage(cgImage: $0) }
        }.value
    }
}

/// A shared postcard as its uploader made it, in its own proportions.
struct SharedPostcardPicture: View {
    let postcard: SharedPostcard
    var size: MapImages.Size = .full
    @EnvironmentObject private var images: MapImages

    var body: some View {
        Group {
            if let image = images.image(for: postcard, size: size) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Quiet.paper)
                    .aspectRatio(postcard.aspect, contentMode: .fit)
                    .overlay {
                        if images.isMissing(postcard, size: size) {
                            Image(systemName: "photo").font(.system(size: 22, weight: .light)).foregroundStyle(Quiet.faint)
                                .accessibilityLabel(Text("这张明信片的画面找不到了。"))
                        } else {
                            ProgressView().tint(Quiet.faint)
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: postcard.place))
    }
}

/// The square picture on a map pin.
struct PinThumbnail: View {
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().quietPicture()
            } else {
                Quiet.paper
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(3)
        .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Quiet.ink.opacity(0.22), radius: 6, y: 3)
    }
}
