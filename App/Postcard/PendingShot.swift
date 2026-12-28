import CoreGraphics
import Foundation
import UIKit

/// A photo that has been taken but not drawn yet. It is written to disk before the drawing starts and removed once the
/// postcard is saved (or the person drops it), so a failed drawing or an app that iOS closed never costs the photo.
struct PendingShot: Codable, Identifiable, Equatable {
    var id = UUID()
    var created: Date
    var location: GeoPoint?
    /// AI 构图's contrast and colour, already in the photo that is drawn but not in the camera's own file.
    var look: ToneLook?
}

/// The folder of photos waiting to be drawn, inside the postcards' own folder.
struct PendingShots: Sendable {
    let directory: URL

    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func file(_ id: UUID, _ name: String) -> URL { folder(id).appendingPathComponent(name) }

    /// Writes the photo as it will be drawn, and the camera's own file with it.
    func keep(_ shot: PendingShot, photo: CGImage, original: Data?) throws {
        try FileManager.default.createDirectory(at: folder(shot.id), withIntermediateDirectories: true)
        guard let data = UIImage(cgImage: photo).jpegData(compressionQuality: 0.95) else { throw PostcardStore.StoreError.unwritable }
        try data.write(to: file(shot.id, "photo.jpg"), options: .atomic)
        if let original { try original.write(to: file(shot.id, "original"), options: .atomic) }
        // Written last: a folder without it was never finished.
        try JSONEncoder.postcards.encode(shot).write(to: file(shot.id, "shot.json"), options: .atomic)
    }

    /// Everything still waiting, the newest first.
    func all() -> [PendingShot] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> PendingShot? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("shot.json")),
                  let shot = try? JSONDecoder.postcards.decode(PendingShot.self, from: data),
                  FileManager.default.fileExists(atPath: file(shot.id, "photo.jpg").path) else {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            return shot
        }
        .sorted { $0.created > $1.created }
    }

    func photo(of shot: PendingShot) -> CGImage? {
        guard let data = try? Data(contentsOf: file(shot.id, "photo.jpg")) else { return nil }
        return try? PhotoInput.uprightImage(from: data, longEdge: 4096)
    }

    func original(of shot: PendingShot) -> Data? { try? Data(contentsOf: file(shot.id, "original")) }

    /// What 存原图 puts in the photo library: the camera's own file in the colours on screen, or the photo itself for
    /// imported ones.
    func best(of shot: PendingShot) -> Data? {
        if let original = original(of: shot) { return ToneRenderer.developed(original, look: shot.look ?? .none) ?? original }
        return try? Data(contentsOf: file(shot.id, "photo.jpg"))
    }

    func remove(_ shot: PendingShot) { try? FileManager.default.removeItem(at: folder(shot.id)) }
}
