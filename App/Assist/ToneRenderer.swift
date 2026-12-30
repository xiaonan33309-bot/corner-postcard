import CoreImage
import ImageIO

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

    /// The camera's own file with the colours the drawing screen shows: AI 构图's look on the whole photo at full size,
    /// and without the HDR layer, which Photos would brighten it with. Date, place, camera and orientation stay.
    static func developed(_ data: Data, look: ToneLook) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let plain = CGImageSourceCreateImageAtIndex(source, index, nil),
              let toned = apply(look, to: plain) else { return nil }
        var properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        // Apple's private notes describe the HDR layer that is gone now.
        properties[kCGImagePropertyMakerAppleDictionary] = nil
        properties[kCGImageDestinationLossyCompressionQuality] = 0.95
        for format in [type, "public.jpeg" as CFString] {
            let result = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(result, format, 1, nil) else { continue }
            CGImageDestinationAddImage(target, opaque(toned), properties as CFDictionary)
            if CGImageDestinationFinalize(target) { return result as Data }
        }
        return nil
    }

    /// The same pixels without the alpha channel Core Image adds, which HEIF would store as a second picture.
    private static func opaque(_ image: CGImage) -> CGImage {
        guard image.alphaInfo == .premultipliedLast, let space = image.colorSpace, let pixels = image.dataProvider else { return image }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                       bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: pixels,
                       decode: nil, shouldInterpolate: true, intent: image.renderingIntent) ?? image
    }
}
