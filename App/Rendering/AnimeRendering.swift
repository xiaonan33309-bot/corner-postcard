import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation
import UIKit

/// Turns a photo into an anime scene on this iPhone, offline. Tests put in their own renderer.
protocol AnimeRendering: Sendable {
    var identifier: String { get }
    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage
}

enum AnimeRenderers {
    /// The one-step drawer where it has been downloaded and the iPhone has the RAM for it; else the student: a
    /// downloaded update, else the copy inside the app. The app always ships one; if it were missing, drawing
    /// fails with a message instead of crashing.
    static var preferred: any AnimeRendering {
        let student: any AnimeRendering = BundledStudentRenderer() ?? MissingModelRenderer()
        guard let turbo = TurboRenderer() else { return student }
        return FallbackRenderer(primary: turbo, backup: student, trial: TurboGuard(version: turbo.version))
    }

    /// Whether a renderer is one of the app's own, which a model update replaces; renderers that tests put in are kept.
    static func isStandard(_ renderer: any AnimeRendering) -> Bool {
        renderer is BundledStudentRenderer || renderer is FallbackRenderer || renderer is MissingModelRenderer
    }
}

/// Stands in when the drawing model cannot be found.
private struct MissingModelRenderer: AnimeRendering {
    let identifier = "missing-model"

    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        throw BundledStudentRenderer.RenderError.failed
    }
}

/// A distilled image-to-image Core ML model bundled as `AnimeStudent.mlmodelc`: input image `photo`, output image
/// `anime`, any size from 256 to 2048 pixels in steps of 16. Very dark photos are lifted first (`DarkLift`, the
/// same numbers the model was trained with), and `AnimeSharpen.mlmodelc` (Real-ESRGAN anime x4, BSD-3-Clause)
/// enlarges the drawing with clean lines so shared postcards stay sharp at 2400 pixels. The model darkens a band
/// along the top edge of the frame (it learned the top of the frame as sky), so the photo is extended upward by
/// `topPad` mirrored rows and that strip is cut from the drawing.
struct BundledStudentRenderer: AnimeRendering {
    static let resource = "AnimeStudent"
    static let sharpenResource = "AnimeSharpen"
    static let workingLongEdge = 1024
    /// Mirrored rows added above the photo; a multiple of 16, as the model needs.
    static let topPad = 160
    /// Long edge of the finished drawing: the width postcards are shared at.
    static let outputLongEdge = Int(PostcardFormat.exportWidth)

    enum RenderError: LocalizedError {
        case failed
        var errorDescription: String? { String(localized: "这张照片无法转换。请重新选一张照片。") }
    }

    let identifier = "bundled-student"
    let modelURL: URL
    let sharpenURL: URL?
    /// Preprocessing for this model version; a downloaded version can bring its own numbers in the manifest.
    let topPad: Int
    let workingLongEdge: Int
    let lift: DarkLift.Numbers
    let finish: DrawingFinish
    let units: MLComputeUnits
    let sharpenUnits: MLComputeUnits

    init?(library: ModelLibrary = .shared) {
        guard let url = library.url(for: Self.resource) else { return nil }
        modelURL = url
        sharpenURL = library.url(for: Self.sharpenResource)
        let params = library.params(ModelCatalog.anime.id)
        func multipleOf16(_ value: Double?, _ fallback: Int, in range: ClosedRange<Int>) -> Int {
            guard let value, value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, Int(value / 16) * 16))
        }
        topPad = multipleOf16(params["topPad"], Self.topPad, in: 0 ... 512)
        workingLongEdge = multipleOf16(params["workingLongEdge"], Self.workingLongEdge, in: 256 ... 2048)
        lift = DarkLift.Numbers(params)
        finish = DrawingFinish(params)
        units = ModelChips.units(params)
        sharpenUnits = ModelChips.units(library.params(ModelCatalog.sharpen.id))
    }

    static func workingSize(width: Int, height: Int, longEdge: Int = workingLongEdge) -> (width: Int, height: Int) {
        let scale = min(1, Double(longEdge) / Double(max(width, height, 1)))
        func side(_ value: Int) -> Int { min(2048, max(256, Int((Double(value) * scale / 16).rounded()) * 16)) }
        return (side(width), side(height))
    }

    /// Size of the finished drawing: the photo's shape with a long edge of `outputLongEdge`.
    static func outputSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = Double(outputLongEdge) / Double(max(width, height, 1))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        let url = modelURL, sharpenURL = sharpenURL, topPad = topPad, workingLongEdge = workingLongEdge, lift = lift
        let finish = finish, units = units, sharpenUnits = sharpenUnits
        let work = Task.detached(priority: .userInitiated) { () throws -> CGImage in
            progress(0.05)
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            let sharpenConfiguration = MLModelConfiguration()
            sharpenConfiguration.computeUnits = sharpenUnits
            let model = try LoadedModels.model(at: url, configuration: configuration)
            try Task.checkCancellation()
            progress(0.2)
            let size = Self.workingSize(width: image.width, height: image.height, longEdge: workingLongEdge)
            guard let photo = DarkLift.prepared(image, width: size.width, height: size.height, topPad: topPad, numbers: lift)
            else { throw RenderError.failed }
            let input = try MLFeatureValue(cgImage: photo, pixelsWide: photo.width, pixelsHigh: photo.height,
                                           pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
            let output = try LoadedModels.predict(model, MLDictionaryFeatureProvider(dictionary: ["photo": input]))
            try Task.checkCancellation()
            guard var buffer = output.featureValue(for: "anime")?.imageBufferValue else { throw RenderError.failed }
            progress(0.6)
            if finish.sharpens, let sharpenURL,
               let sharp = try? Self.sharpen(buffer, modelURL: sharpenURL, configuration: sharpenConfiguration) {
                buffer = sharp
            }
            try Task.checkCancellation()
            progress(0.9)
            let target = Self.outputSize(width: image.width, height: image.height)
            let padded = CIImage(cvPixelBuffer: buffer)
            // Core Image counts y from the bottom, so the mirrored strip is the top of the extent.
            let strip = padded.extent.height * CGFloat(min(topPad, size.height - 1)) / CGFloat(photo.height)
            let drawn = padded.cropped(to: CGRect(x: 0, y: 0, width: padded.extent.width,
                                                  height: (padded.extent.height - strip).rounded()))
            let scaled = drawn.transformed(by: CGAffineTransform(scaleX: CGFloat(target.width) / drawn.extent.width,
                                                                  y: CGFloat(target.height) / drawn.extent.height))
            let context = CIContext(options: [.cacheIntermediates: false])
            guard let result = context.createCGImage(finish.applied(to: scaled), from: CGRect(x: 0, y: 0, width: target.width, height: target.height),
                                                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            else { throw RenderError.failed }
            progress(1)
            return result
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// The drawing enlarged 4x by the sharpening model (`anime` in, `sharp` out).
    static func sharpen(_ buffer: CVPixelBuffer, modelURL: URL, configuration: MLModelConfiguration) throws -> CVPixelBuffer? {
        let model = try LoadedModels.model(at: modelURL, configuration: configuration)
        let input = MLFeatureValue(pixelBuffer: buffer)
        let output = try LoadedModels.predict(model, MLDictionaryFeatureProvider(dictionary: ["anime": input]))
        return output.featureValue(for: "sharp")?.imageBufferValue
    }
}

/// The one-step anime drawer `AnimeTurbo.mlmodelc` (SD-Turbo with the LoRA merged; tools/anime-turbo): image
/// `photo` in, image `anime` out, 512 x 512 only. One pass over the whole photo at 512 x 512 would be too coarse and
/// one pass at 1024 needs about 5.6 GB (version 1 did that and iOS closed the app), so it draws in pieces that each
/// fit: the photo (dark photos lifted, as for the student, whose pairs it was trained on) is laid out at 1024 on its
/// long side, drawn in overlapping 512 tiles blended at their seams, and a 512 overview of the whole photo sets the
/// broad colours, since a tile that sees only snow or only sky cannot tell night from day (TurboTiles). Then it is
/// enlarged by `AnimeSharpen` and stretched to the postcard size. Download only, and only on iPhones with the RAM
/// for it (ModelCatalog.animeTurbo).
struct TurboRenderer: AnimeRendering {
    static let resource = "AnimeTurbo"

    let identifier = "anime-turbo"
    /// The downloaded version, to remember how it behaves on this iPhone.
    let version: Int
    let modelURL: URL
    let sharpenURL: URL?
    /// A model of its own for faces, when one has been downloaded.
    let portraitURL: URL?
    let lift: DarkLift.Numbers
    let finish: DrawingFinish
    let faceNumbers: PortraitPass.Numbers
    /// Faces are redrawn: by the pack itself (PortraitPass) or by the model of their own.
    let portrait: Bool
    private let params: [String: Double]
    /// The chips each function was found to run on when it was installed.
    let units: MLComputeUnits
    let portraitUnits: MLComputeUnits
    let sharpenUnits: MLComputeUnits
    /// Finds the faces in a photo. Tests put in their own.
    var faces: @Sendable (CGImage) -> [CGRect] = { PortraitPass.faces(in: $0) }

    init?(library: ModelLibrary = .shared, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        let params = library.params(ModelCatalog.animeTurbo.id)
        guard memory >= ModelUpdatePlanner.memoryNeeded(ModelCatalog.animeTurbo, params: params),
              let url = library.url(for: Self.resource) else { return nil }
        modelURL = url
        sharpenURL = library.url(for: BundledStudentRenderer.sharpenResource)
        portraitURL = library.url(for: PortraitPass.resource)
        let own = library.params(ModelCatalog.animePortrait.id)
        self.params = params
        lift = DarkLift.Numbers(params)
        finish = DrawingFinish(params)
        faceNumbers = PortraitPass.Numbers(params.merging(own) { $1 })
        units = ModelChips.units(params, found: ModelLibrary.foundUnits)
        if portraitURL == nil {
            portrait = PortraitPass.isAvailable(params: params)
            portraitUnits = ModelChips.units(params, key: "portraitChips", found: ModelLibrary.foundPortraitUnits)
        } else {
            portrait = true
            portraitUnits = ModelChips.units(own, found: ModelLibrary.foundUnits)
        }
        sharpenUnits = ModelChips.units(library.params(ModelCatalog.sharpen.id))
        version = library.installedModels.packs[ModelCatalog.animeTurbo.id]?.version ?? 0
    }

    func render(_ image: CGImage, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        let url = modelURL, sharpenURL = sharpenURL, lift = lift, portrait = portrait
        let units = units, portraitUnits = portraitUnits, sharpenUnits = sharpenUnits
        let portraitURL = portraitURL, faces = faces, finish = finish, faceNumbers = faceNumbers
        let params = params
        let work = Task.detached(priority: .userInitiated) { () throws -> CGImage in
            progress(0.03)
            let configuration = MLModelConfiguration()
            configuration.computeUnits = sharpenUnits
            let drawerConfiguration = MLModelConfiguration()
            drawerConfiguration.computeUnits = units
            var scene: MLModel? = try LoadedModels.model(at: url, configuration: drawerConfiguration)
            try Task.checkCancellation()
            let tile = try Self.tile(of: scene)
            let layout = TurboTiles.Layout(tile: tile, params)
            let canvas = TurboTiles.canvas(width: image.width, height: image.height, layout)
            guard let photo = DarkLift.prepared(image, width: canvas.width, height: canvas.height, numbers: lift),
                  let small = DarkLift.prepared(image, width: tile, height: tile, numbers: lift)
            else { throw BundledStudentRenderer.RenderError.failed }
            func draw(_ picture: CGImage, with model: MLModel?, portrait: Bool = false) throws -> [UInt8] {
                guard let model else { throw BundledStudentRenderer.RenderError.failed }
                let tile = try Self.tile(of: model)
                let input = try MLFeatureValue(cgImage: picture, pixelsWide: tile, pixelsHigh: tile,
                                               pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
                var inputs = ["photo": input]
                inputs[PortraitPass.input] = try PortraitPass.value(portrait, for: model)
                let output = try autoreleasepool {
                    try LoadedModels.predict(model, MLDictionaryFeatureProvider(dictionary: inputs))
                }
                guard let buffer = output.featureValue(for: "anime")?.imageBufferValue,
                      let pixels = TurboTiles.bgra(buffer, width: tile, height: tile)
                else { throw BundledStudentRenderer.RenderError.failed }
                return pixels
            }
            let xs = TurboTiles.starts(canvas.width, layout), ys = TurboTiles.starts(canvas.height, layout)
            let crops = portrait ? PortraitPass.crops(faces: faces(photo), width: canvas.width, height: canvas.height,
                                                      numbers: faceNumbers) : []
            let steps = Double(xs.count * ys.count + 1 + crops.count)
            var done = 0.0
            let overview = try draw(small, with: scene)
            done += 1
            progress(0.05 + 0.8 * done / steps)
            var blend = TurboTiles.Blend(width: canvas.width, height: canvas.height, layout: layout)
            for y in ys {
                for x in xs {
                    try Task.checkCancellation()
                    guard let piece = photo.cropping(to: CGRect(x: x, y: y, width: tile, height: tile))
                    else { throw BundledStudentRenderer.RenderError.failed }
                    blend.add(try draw(piece, with: scene), x: x, y: y)
                    done += 1
                    progress(0.05 + 0.8 * done / steps)
                }
            }
            var drawnPixels = blend.finished(overview: overview)
            var closeups: [PortraitPass.Closeup] = []
            if !crops.isEmpty, #available(iOS 18.0, *) {
                // Faces are redrawn by the portrait function; if it cannot be loaded or fails, they keep the tiles.
                // A model that draws portraits itself just stays loaded. Otherwise only one of the two functions is in
                // memory at a time: on the Neural Engine the weights of each may unpack to about 1.9 GB, and both
                // together would be more than an 8 GB iPhone allows an app.
                let builtIn = portraitURL == nil && (scene.map(PortraitPass.isBuiltIn) ?? false)
                var faceModel = scene
                if !builtIn {
                    faceModel = nil
                    scene = nil
                    LoadedModels.release(url)
                    let settings = portraitURL == nil ? PortraitPass.configuration(units: portraitUnits) : MLModelConfiguration()
                    settings.computeUnits = portraitUnits
                    faceModel = try? LoadedModels.model(at: portraitURL ?? url, configuration: settings)
                }
                defer { if !builtIn { LoadedModels.release(portraitURL ?? url) } }
                if let faceModel {
                    var redrawn = drawnPixels
                    do {
                        closeups = try PortraitPass.apply(&redrawn, photo: photo, crops: crops, tile: try Self.tile(of: faceModel),
                                                          numbers: faceNumbers) { cut in
                            let pixels = try draw(cut, with: faceModel, portrait: true)
                            done += 1
                            progress(0.05 + 0.8 * done / steps)
                            return pixels
                        }
                        drawnPixels = redrawn
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {}
                }
            }
            guard var buffer = TurboTiles.pixelBuffer(drawnPixels, width: canvas.width, height: canvas.height)
            else { throw BundledStudentRenderer.RenderError.failed }
            if finish.sharpens, let sharpenURL,
               let sharp = try? BundledStudentRenderer.sharpen(buffer, modelURL: sharpenURL, configuration: configuration) {
                buffer = sharp
            }
            try Task.checkCancellation()
            progress(0.92)
            let target = BundledStudentRenderer.outputSize(width: image.width, height: image.height)
            let drawn = CIImage(cvPixelBuffer: buffer)
            let scaled = drawn.transformed(by: CGAffineTransform(scaleX: CGFloat(target.width) / drawn.extent.width,
                                                                  y: CGFloat(target.height) / drawn.extent.height))
            let context = CIContext(options: [.cacheIntermediates: false])
            let picture = PortraitPass.laid(closeups, over: scaled, width: canvas.width, height: canvas.height, numbers: faceNumbers)
            guard let result = context.createCGImage(finish.applied(to: picture), from: CGRect(x: 0, y: 0, width: target.width, height: target.height),
                                                     format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            else { throw BundledStudentRenderer.RenderError.failed }
            progress(1)
            return result
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

extension TurboRenderer {
    /// The side of the square pictures the model takes.
    static func tile(of model: MLModel?) throws -> Int {
        guard let image = model?.modelDescription.inputDescriptionsByName["photo"]?.imageConstraint,
              image.pixelsWide == image.pixelsHigh, (128 ... 2048).contains(image.pixelsWide)
        else { throw BundledStudentRenderer.RenderError.failed }
        return image.pixelsWide
    }
}

extension DrawingFinish {
    func applied(to picture: CIImage) -> CIImage {
        guard changesColour else { return picture }
        return picture.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation, kCIInputBrightnessKey: brightness,
        ])
    }
}

/// How the one-step drawer covers a photo with 512 tiles (tools/anime-turbo, checked against drawing the whole
/// photo at once): the canvas is 1024 on its long side, tiles overlap by at least 128 and are blended with linear
/// ramps, and the tiles' broad colours (a 32x box average) are replaced by those of the 512 overview.
enum TurboTiles {
    static let tile = 512
    static let overlap = 128
    static let longSide = 1024
    static let coarse = 32

    /// The numbers above, or a downloaded model's own. The tile is the size the model itself takes.
    struct Layout: Sendable, Equatable {
        var tile = TurboTiles.tile
        var overlap = TurboTiles.overlap
        var longSide = TurboTiles.longSide
        var coarse = TurboTiles.coarse
        /// How much of the overview's broad colours the tiles take: 1 all, 0 none.
        var overview: Float = 1

        static let standard = Layout()

        init(tile: Int = TurboTiles.tile, _ params: [String: Double] = [:]) {
            self.tile = tile
            overlap = params.whole("overlap", tile / 4, in: 0 ... tile / 2)
            longSide = max(tile, params.whole("longSide", TurboTiles.longSide, in: 256 ... 2048))
            coarse = params.whole("coarse", TurboTiles.coarse, in: 8 ... 256)
            overview = Float(params.number("overview", 1, in: 0 ... 1))
        }
    }

    /// The drawing canvas: 1024 on the long side, the short side to scale, at least one tile, multiples of 8.
    static func canvas(width: Int, height: Int, _ layout: Layout = .standard) -> (width: Int, height: Int) {
        let w = max(width, 1), h = max(height, 1)
        let scale = Double(layout.longSide) / Double(max(w, h))
        func side(_ v: Int) -> Int { max(layout.tile, Int((Double(v) * scale / 8).rounded()) * 8) }
        return (side(w), side(h))
    }

    /// Left (or top) edges of the tiles along one side, evenly spread so neighbours overlap by at least `overlap`.
    static func starts(_ length: Int, _ layout: Layout = .standard) -> [Int] {
        let tile = layout.tile, overlap = layout.overlap
        guard length > tile else { return [0] }
        let count = Int((Double(length - overlap) / Double(tile - overlap)).rounded(.up))
        return (0 ..< count).map { Int((Double($0 * (length - tile)) / Double(count - 1)).rounded()) }
    }

    /// Weight of a tile's pixel along one side: ramps up over the overlap where a neighbour exists.
    static func ramp(_ i: Int, start: Int, length: Int, _ layout: Layout = .standard) -> Float {
        let tile = layout.tile, overlap = layout.overlap
        var weight: Float = 1
        if start > 0, i < overlap { weight = min(weight, Float(i + 1) / Float(overlap + 1)) }
        if start + tile < length, i >= tile - overlap { weight = min(weight, Float(tile - i) / Float(overlap + 1)) }
        return weight
    }

    struct Blend {
        let width: Int, height: Int
        let layout: Layout
        private var sum: [Float]
        private var weight: [Float]

        init(width: Int, height: Int, layout: Layout = .standard) {
            self.layout = layout
            self.width = width
            self.height = height
            sum = [Float](repeating: 0, count: width * height * 3)
            weight = [Float](repeating: 0, count: width * height)
        }

        /// Adds one drawn tile (BGRA) at its place.
        mutating func add(_ pixels: [UInt8], x: Int, y: Int) {
            let tile = layout.tile
            for row in 0 ..< tile {
                let wy = TurboTiles.ramp(row, start: y, length: height, layout)
                for column in 0 ..< tile {
                    let w = wy * TurboTiles.ramp(column, start: x, length: width, layout)
                    let source = (row * tile + column) * 4, target = (y + row) * width + x + column
                    sum[target * 3] += w * Float(pixels[source + 2])
                    sum[target * 3 + 1] += w * Float(pixels[source + 1])
                    sum[target * 3 + 2] += w * Float(pixels[source])
                    weight[target] += w
                }
            }
        }

        /// The blended picture (BGRA), its broad colours taken from the overview (BGRA, as large as a tile).
        func finished(overview: [UInt8]) -> [UInt8] {
            let tile = layout.tile
            var tiles = [Float](repeating: 0, count: width * height * 3)
            for i in 0 ..< width * height {
                let w = max(weight[i], 1e-6)
                for c in 0 ..< 3 { tiles[i * 3 + c] = sum[i * 3 + c] / w }
            }
            var whole = [Float](repeating: 0, count: width * height * 3)
            for y in 0 ..< height {
                let sy = min(tile - 1, y * tile / height)
                for x in 0 ..< width {
                    let sx = min(tile - 1, x * tile / width), s = (sy * tile + sx) * 4, t = (y * width + x) * 3
                    whole[t] = Float(overview[s + 2]); whole[t + 1] = Float(overview[s + 1]); whole[t + 2] = Float(overview[s])
                }
            }
            let lowTiles = TurboTiles.lowPass(tiles, width: width, height: height, coarse: layout.coarse)
            let lowWhole = TurboTiles.lowPass(whole, width: width, height: height, coarse: layout.coarse)
            var out = [UInt8](repeating: 255, count: width * height * 4)
            for i in 0 ..< width * height {
                for c in 0 ..< 3 {
                    let v = tiles[i * 3 + c] + (lowWhole[i * 3 + c] - lowTiles[i * 3 + c]) * layout.overview
                    out[i * 4 + 2 - c] = UInt8(max(0, min(255, v.rounded())))
                }
            }
            return out
        }
    }

    /// Box average over `coarse` x `coarse` cells, enlarged back with bilinear interpolation (RGB floats).
    static func lowPass(_ rgb: [Float], width: Int, height: Int, coarse: Int = TurboTiles.coarse) -> [Float] {
        let cw = max(1, width / coarse), ch = max(1, height / coarse)
        var cells = [Float](repeating: 0, count: cw * ch * 3), counts = [Float](repeating: 0, count: cw * ch)
        for y in 0 ..< height {
            let cy = min(ch - 1, y * ch / height)
            for x in 0 ..< width {
                let cx = min(cw - 1, x * cw / width), cell = cy * cw + cx, p = (y * width + x) * 3
                for c in 0 ..< 3 { cells[cell * 3 + c] += rgb[p + c] }
                counts[cell] += 1
            }
        }
        for cell in 0 ..< cw * ch { for c in 0 ..< 3 { cells[cell * 3 + c] /= max(counts[cell], 1) } }
        var out = [Float](repeating: 0, count: width * height * 3)
        for y in 0 ..< height {
            let fy = max(0, min(Float(ch - 1), (Float(y) + 0.5) * Float(ch) / Float(height) - 0.5))
            let y0 = Int(fy), y1 = min(ch - 1, y0 + 1), ty = fy - Float(y0)
            for x in 0 ..< width {
                let fx = max(0, min(Float(cw - 1), (Float(x) + 0.5) * Float(cw) / Float(width) - 0.5))
                let x0 = Int(fx), x1 = min(cw - 1, x0 + 1), tx = fx - Float(x0)
                for c in 0 ..< 3 {
                    let a = cells[(y0 * cw + x0) * 3 + c] * (1 - tx) + cells[(y0 * cw + x1) * 3 + c] * tx
                    let b = cells[(y1 * cw + x0) * 3 + c] * (1 - tx) + cells[(y1 * cw + x1) * 3 + c] * tx
                    out[(y * width + x) * 3 + c] = a * (1 - ty) + b * ty
                }
            }
        }
        return out
    }

    /// The BGRA bytes of a model output buffer, rows packed.
    static func bgra(_ buffer: CVPixelBuffer, width: Int, height: Int) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { target in
            for row in 0 ..< height {
                memcpy(target.baseAddress! + row * width * 4, base + row * stride, width * 4)
            }
        }
        return out
    }

    static func pixelBuffer(_ pixels: [UInt8], width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        pixels.withUnsafeBytes { source in
            for row in 0 ..< height {
                memcpy(base + row * stride, source.baseAddress! + row * width * 4, width * 4)
            }
        }
        return buffer
    }
}

/// Drawing models stay loaded between photos, so the next shot skips the load (several seconds for the
/// 46 MB student). They are let go when iOS warns that memory is low; the next photo loads them again.
enum LoadedModels {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var models: [String: MLModel] = [:]
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    /// One cache entry per model file and function (the one-step drawer holds `anime` and `portrait`).
    static func key(_ url: URL, _ configuration: MLModelConfiguration) -> String {
        var key = url.path
        if #available(iOS 18.0, *), let function = configuration.functionName { key += "#" + function }
        return key
    }

    static func model(at url: URL, configuration: MLModelConfiguration) throws -> MLModel {
        let key = key(url, configuration)
        lock.lock()
        let cached = models[key]
        lock.unlock()
        if let cached { return cached }
        // Loaded outside the lock, so a memory warning on the main thread never waits for a load.
        let loaded = try MLModel(contentsOf: url, configuration: configuration)
        lock.lock()
        defer { lock.unlock() }
        models[key] = loaded
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                              object: nil, queue: nil) { _ in releaseAll() }
        }
        return loaded
    }

    /// One drawing prediction at a time: a cancelled drawing can still be inside `prediction` when the next
    /// starts, and both would share the cached model. Running them one after another also caps peak memory.
    private static let predicting = NSLock()

    static func predict(_ model: MLModel, _ input: MLFeatureProvider) throws -> MLFeatureProvider {
        predicting.lock()
        defer { predicting.unlock() }
        return try model.prediction(from: input)
    }

    /// Lets go of one model file, whichever of its functions are loaded.
    static func release(_ url: URL) {
        lock.lock()
        models = models.filter { $0.key != url.path && !$0.key.hasPrefix(url.path + "#") }
        lock.unlock()
    }

    static func releaseAll() {
        lock.lock()
        models.removeAll()
        lock.unlock()
    }
}

/// Very dark photos are brightened before the student sees them, with the same per-pixel gamma it was trained with
/// (tools/anime-distill/dark.py): mean luma below 0.22 gets gamma log(0.28) / log(luma), at least 0.45.
enum DarkLift {
    static let darkLuma = 0.22
    static let targetLuma = 0.28
    static let minimumGamma = 0.45

    /// The three numbers above, or a downloaded model's own (manifest params `darkLuma`, `targetLuma`,
    /// `minimumGamma`).
    struct Numbers: Sendable, Equatable {
        var darkLuma = DarkLift.darkLuma
        var targetLuma = DarkLift.targetLuma
        var minimumGamma = DarkLift.minimumGamma

        static let trained = Numbers()

        init() {}

        init(_ params: [String: Double]) {
            func value(_ key: String, _ fallback: Double) -> Double {
                guard let value = params[key], value.isFinite, value > 0, value < 1 else { return fallback }
                return value
            }
            darkLuma = value("darkLuma", DarkLift.darkLuma)
            targetLuma = value("targetLuma", DarkLift.targetLuma)
            minimumGamma = value("minimumGamma", DarkLift.minimumGamma)
        }
    }

    static func gamma(forMeanLuma luma: Double, numbers: Numbers = .trained) -> Double {
        guard luma < numbers.darkLuma else { return 1 }
        return max(numbers.minimumGamma, min(1, log(numbers.targetLuma) / log(max(luma, 0.01))))
    }

    /// Mean Rec. 709 luma (0...1) of the image drawn at 64 x 64, as dark.py measures it.
    static func meanLuma(_ image: CGImage) -> Double {
        guard let pixels = rgba(image, width: 64, height: 64) else { return 1 }
        var sum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])
        }
        return sum / 255 / Double(64 * 64)
    }

    /// The photo at the working size, lifted when it is very dark, with `topPad` rows mirrored above it
    /// (row i of the strip is photo row topPad - i, like PyTorch's reflect padding).
    static func prepared(_ image: CGImage, width: Int, height: Int, topPad: Int = 0, numbers: Numbers = .trained) -> CGImage? {
        guard var pixels = rgba(image, width: width, height: height) else { return nil }
        let pad = min(max(0, topPad), height - 1)
        if pad > 0 {
            let row = width * 4
            var strip = [UInt8](repeating: 0, count: pad * row)
            for i in 0 ..< pad {
                let source = (pad - i) * row
                strip.replaceSubrange(i * row ..< (i + 1) * row, with: pixels[source ..< source + row])
            }
            pixels = strip + pixels
        }
        let paddedHeight = height + pad
        let g = gamma(forMeanLuma: meanLuma(image), numbers: numbers)
        if g < 1 {
            let table = (0 ..< 256).map { UInt8((255 * pow(Double($0) / 255, g)).rounded()) }
            for i in pixels.indices where i % 4 != 3 { pixels[i] = table[Int(pixels[i])] }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: paddedHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// RGBA bytes of the image drawn at this size in sRGB.
    static func rgba(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
