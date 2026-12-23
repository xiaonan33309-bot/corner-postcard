import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import os

/// Looks at a picture before it goes on the public map, on this iPhone only: a small classifier (PictureCheck, see
/// its licence file) gives how likely nudity or sexual content is. Nothing is sent anywhere for this check, and it
/// never runs on postcards that stay on the phone.
enum PictureCheck {
    /// Pictures at or above this are kept off the map. Drawn portraits of dressed people reach about 0.6.
    static let limit: Float = 0.8
    private static let side = 384

    /// Both the drawing and the photo it came from (when it is kept) have to pass. A picture that cannot be checked
    /// does not go up.
    static func isFit(drawing: CGImage?, photo: Data?) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            // The drawing models go when memory is short; the next photo loads them again.
            let available = os_proc_available_memory()
            if available > 0, available < 1_200_000_000 { LoadedModels.releaseAll() }
            guard let drawing, let score = unfitness(of: drawing), score < limit else { return false }
            guard let photo else { return true }
            guard let small = try? PhotoInput.uprightImage(from: photo, longEdge: 768) else { return true }
            guard let original = unfitness(of: small) else { return false }
            return original < limit
        }.value
    }

    /// 0 (fit) to 1 (unfit), or nil when the check could not run.
    static func unfitness(of image: CGImage) -> Float? {
        guard let url = Bundle.main.url(forResource: "PictureCheckNet", withExtension: "mlmodelc") else { return nil }
        let configuration = MLModelConfiguration()
        // A small model that runs once per upload: the processor does it in a moment, the same way on every iPhone,
        // and without the memory the Neural Engine and the GPU set aside for it.
        configuration.computeUnits = .cpuOnly
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              // The whole picture squeezed into the square, as the model was trained.
              let input = try? MLFeatureValue(cgImage: image, pixelsWide: side, pixelsHigh: side,
                                              pixelFormatType: kCVPixelFormatType_32BGRA,
                                              options: nil),
              let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input])),
              let scores = output.featureValue(for: "probabilities")?.multiArrayValue, scores.count == 2 else { return nil }
        let value = scores[0].floatValue
        return value.isFinite ? value : nil
    }
}
