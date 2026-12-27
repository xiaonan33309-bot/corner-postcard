import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    enum SaveError: LocalizedError, Equatable {
        case denied, full, failed
        /// The photo library's own error number, shown so that a report from a person says what went wrong.
        case refused(Int)

        var errorDescription: String? {
            switch self {
            case .denied: return String(localized: "没有相册写入权限。请在「设置」里允许街角明信片添加照片。")
            case .full: return String(localized: "存储空间不足，没能保存。")
            case .failed: return String(localized: "没能存进相册，请再试一次。")
            case .refused(let code): return String(localized: "没能存进相册，请再试一次。") + " (\(code))"
            }
        }

        init(_ error: Error) {
            if let own = error as? SaveError { self = own; return }
            let code = (error as NSError).code
            guard (error as NSError).domain == PHPhotosErrorDomain else { self = .refused(code); return }
            switch code {
            case 3305: self = .full // notEnoughSpace
            case 3310, 3311: self = .denied // accessRestricted, accessUserDenied
            default: self = .refused(code)
            }
        }
    }

    static func save(_ image: UIImage, asPNG: Bool) async throws {
        try await allow()
        // Encoding a 2400-pixel image takes a moment: off the main thread.
        let encoded = await Task.detached(priority: .userInitiated) {
            asPNG ? image.pngData() : image.jpegData(compressionQuality: 0.95)
        }.value
        guard let data = encoded else { throw SaveError.failed }
        try await save(data: data)
    }

    /// Saves an already encoded photo (HEIF, JPEG or PNG) as it is, metadata included. A file the library will not
    /// take is offered once more as a JPEG of the same size.
    static func save(data: Data) async throws {
        try await allow()
        do {
            try await add(data)
        } catch {
            let problem = SaveError(error)
            guard case .refused = problem,
                  let plain = await Task.detached(priority: .userInitiated, operation: { jpeg(from: data) }).value,
                  (try? await add(plain)) != nil else { throw problem }
        }
    }

    private static func allow() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
    }

    /// Handed over as a file, not as data: iOS 26.6 and 26.7 re-encode photos given as data and drop their date,
    /// place and camera (https://developer.apple.com/forums/thread/845667).
    private static func add(_ data: Data) async throws {
        let file = try await Task.detached(priority: .userInitiated) { try temporaryFile(for: data) }.value
        defer { try? FileManager.default.removeItem(at: file) }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil)
        }
    }

    /// The photo under a name whose ending says what it is; the library goes by it.
    static func temporaryFile(for data: Data) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let ending = UTType(type as String)?.preferredFilenameExtension else { throw SaveError.failed }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ending)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// The same photo as a JPEG, with its orientation, date and camera.
    static func jpeg(from data: Data) -> Data? {
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(target, source, CGImageSourceGetPrimaryImageIndex(source),
                                             [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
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
