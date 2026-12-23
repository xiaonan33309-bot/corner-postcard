import CoreGraphics
import CoreML
import Foundation
import Vision

/// Faces get a second, closer drawing: the one-step drawer's `portrait` function (the same SD-Turbo base with the
/// portrait LoRA, tools/portrait-anime) redraws a head-and-shoulders square of the photo as a gently beautified anime
/// character who is still recognisably the same person, and that square is blended over the tile drawing with soft
/// edges. Only when the downloaded animeturbo pack says it holds the function (manifest param `portrait` = 1); when
/// it does not, or anything fails, faces keep the tile drawing. The geometry and pixel steps are plain functions so
/// they can be tested without a model.
enum PortraitPass {
    static let functionName = "portrait"
    /// The model of its own for faces (ModelCatalog.animePortrait).
    static let resource = "AnimePortrait"
    /// At most this many faces are redrawn, largest first.
    static let maxFaces = 4
    /// The head-and-shoulders square: side = face height x `spread`, its centre `drop` face heights below the face's.
    static let spread = 2.4
    static let drop = 0.25
    /// Faces whose square would be smaller than this on the 1024 canvas are left to the tile drawing: upscaled to
    /// 512 they would come back blurry.
    static let minimumSide = 192
    /// A face may come out lighter than in the photo, but by no more than this (mean luma, 0-255). The portrait
    /// teacher sometimes draws dark skin light; dark skin must clearly stay dark.
    static let maxLighter: Float = 40

    /// The numbers above, or a downloaded model's own.
    struct Numbers: Sendable, Equatable {
        var maxFaces = PortraitPass.maxFaces
        var spread = PortraitPass.spread
        var drop = PortraitPass.drop
        var minimumSide = PortraitPass.minimumSide
        var maxLighter = PortraitPass.maxLighter
        /// How much of the redrawn face shows: 1 all of it, 0 none.
        var strength: Float = 1

        static let standard = Numbers()

        init(_ params: [String: Double] = [:]) {
            maxFaces = params.whole("portraitFaces", PortraitPass.maxFaces, in: 0 ... 12)
            spread = params.number("portraitSpread", PortraitPass.spread, in: 1 ... 5)
            drop = params.number("portraitDrop", PortraitPass.drop, in: -1 ... 1)
            minimumSide = params.whole("portraitMinimumSide", PortraitPass.minimumSide, in: 32 ... 1024)
            maxLighter = Float(params.number("portraitMaxLighter", Double(PortraitPass.maxLighter), in: 0 ... 255))
            strength = Float(params.number("portraitStrength", 1, in: 0 ... 1))
        }
    }

    /// A face box and the square drawn around it, in canvas pixels, origin top left.
    struct Crop: Equatable {
        var x: Int, y: Int, side: Int
        /// The face inside the square, relative to the square's top-left corner.
        var faceX: Double, faceY: Double, faceWidth: Double, faceHeight: Double
    }

    /// Whether the installed pack carries the portrait function.
    static func isAvailable(params: [String: Double]) -> Bool { params.isOn("portrait", false) && !params.isOn(failed, false) }

    /// Kept with the installed pack when its portrait function could not be loaded on this iPhone.
    static let failed = "portraitFailed"

    /// A pack of this interface has one function for both drawings, told which by the input below.
    static let oneFunctionInterface = 3
    static let input = "portrait"

    /// Whether the model draws portraits itself, without its `portrait` function.
    static func isBuiltIn(_ model: MLModel) -> Bool { model.modelDescription.inputDescriptionsByName[input] != nil }

    /// The input's value: 1 draws a portrait, 0 anything else.
    static func value(_ portrait: Bool, for model: MLModel) throws -> MLFeatureValue? {
        guard let wanted = model.modelDescription.inputDescriptionsByName[input]?.multiArrayConstraint else { return nil }
        let array = try MLMultiArray(shape: wanted.shape, dataType: wanted.dataType)
        for i in 0 ..< array.count { array[i] = portrait ? 1 : 0 }
        return MLFeatureValue(multiArray: array)
    }

    /// Loads the portrait function instead of the default one, on the same hardware the drawing uses.
    @available(iOS 18.0, *)
    static func configuration(units: MLComputeUnits = .all) -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        configuration.functionName = functionName
        return configuration
    }

    /// The squares to redraw for Vision face boxes (normalised, origin bottom left) on a canvas.
    static func crops(faces: [CGRect], width: Int, height: Int, numbers: Numbers = .standard) -> [Crop] {
        let boxes = faces
            .map { CGRect(x: $0.minX * Double(width), y: (1 - $0.maxY) * Double(height),
                          width: $0.width * Double(width), height: $0.height * Double(height)) }
            .sorted { $0.width * $0.height > $1.width * $1.height }
        var out: [Crop] = []
        for box in boxes.prefix(numbers.maxFaces) {
            var side = Int((box.height * numbers.spread).rounded())
            side = min(side, width, height)
            guard side >= numbers.minimumSide else { continue }
            let cx = box.midX, cy = box.midY + numbers.drop * box.height
            let x = max(0, min(width - side, Int((cx - Double(side) / 2).rounded())))
            let y = max(0, min(height - side, Int((cy - Double(side) / 2).rounded())))
            out.append(Crop(x: x, y: y, side: side, faceX: box.minX - Double(x), faceY: box.minY - Double(y),
                            faceWidth: box.width, faceHeight: box.height))
        }
        return out
    }

    /// Blend weight inside a square of `side` pixels: an ellipse around the head (hair, face, neck), 1 in its inner
    /// part and fading to 0 at its rim, so the redrawn face melts into the tile drawing.
    static func mask(_ crop: Crop) -> [Float] {
        let side = crop.side
        let cx = crop.faceX + crop.faceWidth / 2
        let cy = crop.faceY + crop.faceHeight * 0.45
        let rx = max(1, crop.faceWidth * 1.05), ry = max(1, crop.faceHeight * 1.2)
        // The square's own border fades too, so no seam shows where the ellipse leaves the square.
        let border = max(1, Double(side) * 0.08)
        func edge(_ i: Int) -> Double { min(1, Double(min(i, side - 1 - i)) / border) }
        var out = [Float](repeating: 0, count: side * side)
        for row in 0 ..< side {
            let dy = (Double(row) + 0.5 - cy) / ry
            for column in 0 ..< side {
                let dx = (Double(column) + 0.5 - cx) / rx
                let r = (dx * dx + dy * dy).squareRoot()
                // Full weight to 0.7 of the radius, then a smooth fall to 0 at the rim.
                let t = max(0, min(1, (1 - r) / 0.3)) * edge(row) * edge(column)
                out[row * side + column] = Float(t * t * (3 - 2 * t))
            }
        }
        return out
    }

    /// Mean luma (0-255) of the central part of the face in a BGRA square of `side` pixels.
    static func faceLuma(_ pixels: [UInt8], side: Int, crop: Crop) -> Float {
        let x0 = max(0, Int(crop.faceX + crop.faceWidth * 0.25)), x1 = min(side, Int(crop.faceX + crop.faceWidth * 0.75))
        let y0 = max(0, Int(crop.faceY + crop.faceHeight * 0.3)), y1 = min(side, Int(crop.faceY + crop.faceHeight * 0.8))
        guard x1 > x0, y1 > y0 else { return 0 }
        var sum: Float = 0
        for row in y0 ..< y1 {
            for column in x0 ..< x1 {
                let p = (row * side + column) * 4
                sum += 0.114 * Float(pixels[p]) + 0.587 * Float(pixels[p + 1]) + 0.299 * Float(pixels[p + 2])
            }
        }
        return sum / Float((x1 - x0) * (y1 - y0))
    }

    /// Darkens a drawn square whose face came out much lighter than the photo's, so dark skin stays dark.
    /// Returns the factor used (1 = unchanged).
    @discardableResult
    static func keepSkinDark(_ drawn: inout [UInt8], photo: [UInt8], side: Int, crop: Crop,
                             maxLighter: Float = PortraitPass.maxLighter) -> Float {
        let before = faceLuma(photo, side: side, crop: crop), after = faceLuma(drawn, side: side, crop: crop)
        guard after > before + maxLighter, after > 0 else { return 1 }
        let factor = (before + maxLighter) / after
        for i in stride(from: 0, to: drawn.count, by: 4) {
            for c in 0 ..< 3 { drawn[i + c] = UInt8(max(0, min(255, (Float(drawn[i + c]) * factor).rounded()))) }
        }
        return factor
    }

    /// Resamples a BGRA square (bilinear) to another size.
    static func resized(_ pixels: [UInt8], from: Int, to: Int) -> [UInt8] {
        guard from != to else { return pixels }
        var out = [UInt8](repeating: 255, count: to * to * 4)
        let scale = Double(from) / Double(to)
        for row in 0 ..< to {
            let fy = max(0, min(Double(from - 1), (Double(row) + 0.5) * scale - 0.5))
            let y0 = Int(fy), y1 = min(from - 1, y0 + 1), ty = Float(fy - Double(y0))
            for column in 0 ..< to {
                let fx = max(0, min(Double(from - 1), (Double(column) + 0.5) * scale - 0.5))
                let x0 = Int(fx), x1 = min(from - 1, x0 + 1), tx = Float(fx - Double(x0))
                for c in 0 ..< 3 {
                    let a = Float(pixels[(y0 * from + x0) * 4 + c]) * (1 - tx) + Float(pixels[(y0 * from + x1) * 4 + c]) * tx
                    let b = Float(pixels[(y1 * from + x0) * 4 + c]) * (1 - tx) + Float(pixels[(y1 * from + x1) * 4 + c]) * tx
                    out[(row * to + column) * 4 + c] = UInt8(max(0, min(255, (a * (1 - ty) + b * ty).rounded())))
                }
            }
        }
        return out
    }

    /// Lays a drawn BGRA square (crop.side pixels) over the canvas (BGRA, `width` wide) with the mask's weights.
    static func blend(_ canvas: inout [UInt8], width: Int, piece: [UInt8], crop: Crop, mask: [Float]) {
        let side = crop.side
        for row in 0 ..< side {
            for column in 0 ..< side {
                let w = mask[row * side + column]
                guard w > 0 else { continue }
                let s = (row * side + column) * 4, t = ((crop.y + row) * width + crop.x + column) * 4
                for c in 0 ..< 3 {
                    let v = Float(canvas[t + c]) * (1 - w) + Float(piece[s + c]) * w
                    canvas[t + c] = UInt8(max(0, min(255, v.rounded())))
                }
            }
        }
    }

    /// Face boxes in a picture (Vision, normalised, origin bottom left); none when detection fails.
    static func faces(in image: CGImage) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).map(\.boundingBox)
    }

    /// The BGRA bytes of a square cut of a picture, `side` pixels.
    static func pixels(of image: CGImage, crop: Crop) -> [UInt8]? {
        guard let cut = image.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.side, height: crop.side)) else { return nil }
        var out = [UInt8](repeating: 0, count: crop.side * crop.side * 4)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn = out.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: crop.side, height: crop.side, bitsPerComponent: 8,
                                          bytesPerRow: crop.side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: info) else { return false }
            context.draw(cut, in: CGRect(x: 0, y: 0, width: crop.side, height: crop.side))
            return true
        }
        return drawn ? out : nil
    }

    /// Redraws the faces of `photo` (the lifted canvas-sized photo the tiles were drawn from) into `canvas`.
    /// `draw` runs the portrait function on a picture of `tile` pixels and returns BGRA bytes. Returns how many faces were redrawn.
    @discardableResult
    static func apply(_ canvas: inout [UInt8], photo: CGImage, crops: [Crop], tile: Int = TurboTiles.tile, numbers: Numbers = .standard,
                      draw: (CGImage) throws -> [UInt8]) throws -> Int {
        var count = 0
        for crop in crops {
            try Task.checkCancellation()
            guard let cut = photo.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.side, height: crop.side)),
                  let original = pixels(of: photo, crop: crop) else { continue }
            var piece = resized(try draw(cut), from: tile, to: crop.side)
            keepSkinDark(&piece, photo: original, side: crop.side, crop: crop, maxLighter: numbers.maxLighter)
            blend(&canvas, width: photo.width, piece: piece, crop: crop, mask: mask(crop).map { $0 * numbers.strength })
            count += 1
        }
        return count
    }
}
