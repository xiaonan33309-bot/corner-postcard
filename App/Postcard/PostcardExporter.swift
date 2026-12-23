import Photos
import SwiftUI
import UIKit

@MainActor
enum PostcardExporter {
    /// The front as a 2400-pixel-wide image. Rounded corners stay transparent, so it is written as PNG.
    static func image(layout: PostcardLayout, content: PostcardContent, width: CGFloat = PostcardFormat.exportWidth) -> UIImage? {
        let renderer = ImageRenderer(content: PostcardFront(layout: layout, content: content))
        renderer.scale = width / PostcardFormat.size.width
        renderer.isOpaque = false
        return renderer.uiImage
    }

    /// Writes a PNG to a temporary file named for the share sheet.
    static func shareFile(_ image: UIImage, serial: Int) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(String(localized: "街角明信片") + "-No." + String(serial) + ".png")
        try await writePNG(image, to: url)
        return url
    }

    /// Encodes and writes off the main thread.
    nonisolated static func writePNG(_ image: UIImage, to url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            guard let data = image.pngData() else { throw PhotoSaver.SaveError.failed }
            try data.write(to: url, options: .atomic)
        }.value
    }
}

/// Adds images to the photo library with add-only access.
enum PhotoSaver {
    enum SaveError: LocalizedError {
        case denied, failed

        var errorDescription: String? {
            switch self {
            case .denied: return String(localized: "没有相册写入权限。请在「设置」里允许街角明信片添加照片。")
            case .failed: return String(localized: "没能存进相册，请再试一次。")
            }
        }
    }

    static func save(_ image: UIImage, asPNG: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        // Encoding a 2400-pixel image takes a moment: off the main thread.
        let encoded = await Task.detached(priority: .userInitiated) {
            asPNG ? image.pngData() : image.jpegData(compressionQuality: 0.95)
        }.value
        guard let data = encoded else { throw SaveError.failed }
        try await save(data: data)
    }

    /// Saves an already encoded photo (HEIF, JPEG or PNG) as it is, metadata included.
    static func save(data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
        } catch {
            throw SaveError.failed
        }
    }
}

/// The system share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var completion: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in completion(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
