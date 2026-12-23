import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Images drawn inside the brand postmark.
enum PostmarkArt {
    /// The App Store page. Shared images carry it inside the postmark so friends can find the app.
    static let downloadURL = "https://apps.apple.com/app/id6837998741"

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A white line drawing of the picture with its strength in the alpha channel, ready to be tinted.
    static func lineArt(from image: CGImage, side: CGFloat = 260) -> UIImage? {
        let input = CIImage(cgImage: image)
        let crop = min(input.extent.width, input.extent.height)
        let square = input.cropped(to: CGRect(x: input.extent.midX - crop / 2, y: input.extent.midY - crop / 2,
                                              width: crop, height: crop))
        let scale = side / crop
        let small = square.transformed(by: CGAffineTransform(translationX: -square.extent.minX, y: -square.extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let gray = CIFilter.colorControls()
        gray.inputImage = small
        gray.saturation = 0
        gray.contrast = 1.25
        let edges = CIFilter.edges()
        edges.inputImage = gray.outputImage
        edges.intensity = 5
        guard let lines = edges.outputImage else { return nil }
        // Alpha follows edge strength; colour is white so SwiftUI can tint it.
        let alpha = CIFilter.colorMatrix()
        alpha.inputImage = lines
        alpha.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alpha.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alpha.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        alpha.aVector = CIVector(x: 0.9, y: 1.6, z: 0.5, w: 0)
        alpha.biasVector = CIVector(x: 1, y: 1, z: 1, w: -0.08)
        guard let tinted = alpha.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: side, height: side)),
              let result = context.createCGImage(tinted, from: tinted.extent) else { return nil }
        return UIImage(cgImage: result)
    }

    /// The download code as crisp modules: white with alpha, one pixel per module, no quiet zone of its own.
    static func downloadCode() -> UIImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(downloadURL.utf8)
        generator.correctionLevel = "M"
        guard let code = generator.outputImage else { return nil }
        let invert = CIFilter.colorInvert()
        invert.inputImage = code
        let mask = CIFilter.maskToAlpha()
        mask.inputImage = invert.outputImage
        guard let modules = mask.outputImage,
              let result = context.createCGImage(modules, from: code.extent) else { return nil }
        return UIImage(cgImage: result)
    }
}
