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
        if look.contrast != 0, let filter = CIFilter(name: "CIColorCurves") {
            // The iPhone's photos are Display P3; its brightness steps are the same as sRGB's.
            filter.setValue(picture, forKey: kCIInputImageKey)
            filter.setValue(curve(contrast: look.contrast), forKey: "inputCurvesData")
            filter.setValue(CIVector(x: 0, y: 1), forKey: "inputCurvesDomain")
            filter.setValue(CGColorSpace(name: CGColorSpace.displayP3)!, forKey: "inputColorSpace")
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

    /// Contrast for a brightness in linear light, 0...1 to 0...1. In the middle it is a straight line around 0.5, as
    /// CIColorControls draws it. That line leaves the range, though: at 0.26 everything darker than about a third of
    /// the way up turned pure black. Here both ends bend softly, so dark coats and bright clouds keep their detail.
    static func contrasted(_ value: Double, by contrast: Double) -> Double {
        let slope = 1 + contrast
        let x = min(max(value, 0), 1)
        guard contrast > 0 else { return 0.5 + (x - 0.5) * slope }
        if x > 0.5 { return 1 - contrasted(1 - x, by: contrast) }
        let softness = 0.31 * contrast
        func bent(_ x: Double) -> Double { softness * log(1 + exp((0.5 + (x - 0.5) * slope) / softness)) }
        return 0.5 * (bent(x) - bent(0)) / (bent(0.5) - bent(0))
    }

    /// `contrasted` as the table CIColorCurves reads: red, green and blue for evenly spaced sRGB values.
    private static func curve(contrast: Double) -> Data {
        let steps = 1024
        var table: [Float] = []
        table.reserveCapacity(steps * 3)
        for step in 0..<steps {
            let encoded = Double(step) / Double(steps - 1)
            let linear = encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
            let result = contrasted(linear, by: contrast)
            let shown = result <= 0.0031308 ? result * 12.92 : 1.055 * pow(result, 1 / 2.4) - 0.055
            table += [Float(shown), Float(shown), Float(shown)]
        }
        return table.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The look for a photo taken without AI 构图, by the same rules, read from the finished photo.
    static func suggestedLook(for data: Data) -> ToneLook {
        guard let image = try? PhotoInput.uprightImage(from: data, longEdge: 1024) else { return .none }
        let reading = SceneReader().read(image)
        return ShotCoach.cameraPlan(for: reading, intent: ShotCoach.intents(for: reading).first ?? .scenery, focus: nil).look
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
