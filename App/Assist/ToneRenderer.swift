import CoreImage

/// Applies AI 构图's look (contrast, vibrance, lifted shadows, recovered highlights) to a picture.
enum ToneRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func apply(_ look: ToneLook, to image: CGImage) -> CGImage? {
        if look.isNone { return image }
        var picture = CIImage(cgImage: image)
        if look.shadows > 0 || look.highlights > 0, let filter = CIFilter(name: "CIHighlightShadowAdjust") {
            filter.setValue(picture, forKey: kCIInputImageKey)
            filter.setValue(look.shadows, forKey: "inputShadowAmount")
            filter.setValue(1 - min(max(look.highlights, 0), 1), forKey: "inputHighlightAmount")
            picture = filter.outputImage ?? picture
        }
        if look.contrast != 0, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(picture, forKey: kCIInputImageKey)
            filter.setValue(1 + look.contrast, forKey: kCIInputContrastKey)
            filter.setValue(1, forKey: kCIInputSaturationKey)
            filter.setValue(0, forKey: kCIInputBrightnessKey)
            picture = filter.outputImage ?? picture
        }
        if look.vibrance != 0, let filter = CIFilter(name: "CIVibrance") {
            filter.setValue(picture, forKey: kCIInputImageKey)
            filter.setValue(look.vibrance, forKey: "inputAmount")
            picture = filter.outputImage ?? picture
        }
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(picture, from: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                     format: .RGBA8, colorSpace: space)
    }
}
