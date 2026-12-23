import CoreGraphics
import CoreImage

/// Crops a photo to AI 构图's framing: turned level, then the window cut out, so the photo is exactly what the
/// viewfinder showed.
enum FramingRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// How large to decode the camera's photo so the window comes out about `output` pixels on its long edge.
    static func sourceLongEdge(for framing: Framing, output: Int) -> Int {
        min(4096, Int((Double(output) / max(framing.scale, 0.3)).rounded()))
    }

    static func crop(_ image: CGImage, to framing: Framing) -> CGImage? {
        if framing.isIdentity { return image }
        let width = Double(image.width), height = Double(image.height)
        // Core Image counts y up from the bottom.
        let centre = CGPoint(x: framing.centre.x * width, y: (1 - framing.centre.y) * height)
        let radians = -framing.angle * .pi / 180
        let turn = CGAffineTransform(translationX: centre.x, y: centre.y)
            .rotated(by: radians)
            .translatedBy(x: -centre.x, y: -centre.y)
        let picture = CIImage(cgImage: image).clampedToExtent().transformed(by: turn)
        let window = CGRect(x: centre.x - framing.scale * width / 2, y: centre.y - framing.scale * height / 2,
                            width: framing.scale * width, height: framing.scale * height).integral
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(picture, from: window, format: .RGBA8, colorSpace: space)
    }
}
