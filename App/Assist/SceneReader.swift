import AVFoundation
import CoreImage
import CoreML
import Vision

/// Reads one viewfinder frame on this iPhone with Apple's Vision models: people and their bodies, faces and
/// which way they look, salient things, the horizon, straight lines and where they meet, brightness, and
/// the kind of scene. Nothing leaves the device.
final class SceneReader: @unchecked Sendable {
    /// The trained view model (Resources/ViewAdjustNet.mlpackage, or a downloaded update): from a whole frame, which
    /// window of it makes the best picture, as learned from featured and quality photos.
    private lazy var adjustModel: VNCoreMLModel? = {
        guard let url = ModelLibrary.shared.url(for: "ViewAdjustNet") else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        return (try? MLModel(contentsOf: url, configuration: configuration)).flatMap { try? VNCoreMLModel(for: $0) }
    }()

    /// Reads an upright still image, used for the sample street when there is no camera.
    func read(_ image: CGImage) -> SceneReading {
        var reading = SceneReading()
        fill(&reading, handler: VNImageRequestHandler(cgImage: image, orientation: .up))
        let small = Self.grey(image, width: 120, height: 160)
        reading.luminance = Self.luminance(grey: small, width: 120, height: 160)
        finish(&reading, grey: small)
        return reading
    }

    /// Reads a camera buffer. The buffer is the sensor's landscape image; `orientation` turns it upright.
    func read(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .right) -> SceneReading {
        var reading = SceneReading()
        fill(&reading, handler: VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation))
        let small = Self.grey(buffer, orientation: orientation, width: 120, height: 160)
        reading.luminance = Self.luminance(grey: small, width: 120, height: 160)
        finish(&reading, grey: small)
        return reading
    }

    private func fill(_ reading: inout SceneReading, handler: VNImageRequestHandler) {
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let faces = VNDetectFaceLandmarksRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let poses = VNDetectHumanBodyPoseRequest()
        let horizon = VNDetectHorizonRequest()
        let classify = VNClassifyImageRequest()
        var requests: [VNRequest] = [saliency, faces, humans, poses, horizon, classify]
        let adjust = adjustModel.map { model -> VNCoreMLRequest in
            let request = VNCoreMLRequest(model: model)
            // Trained on whole views squashed to 224 x 224.
            request.imageCropAndScaleOption = .scaleFill
            return request
        }
        if let adjust { requests.append(adjust) }
        try? handler.perform(requests)
        if let adjust { reading.learned = Self.learnedWindow(from: adjust.results ?? []) }

        let faceObservations = (faces.results ?? []).filter { $0.confidence > 0.6 }
        let poseObservations = poses.results ?? []
        var people: [PersonReading] = []
        for human in (humans.results ?? []).filter({ $0.confidence > 0.5 }) {
            let box = Self.topLeft(human.boundingBox)
            var person = PersonReading(body: box)
            if let face = faceObservations.first(where: { box.contains(Self.centre(Self.topLeft($0.boundingBox))) }) {
                person.face = Self.topLeft(face.boundingBox)
                person.gaze = Self.gaze(of: face)
            }
            if let pose = poseObservations.first(where: { observation in
                guard let point = try? observation.recognizedPoint(.neck), point.confidence > 0.3 else { return false }
                return box.contains(CGPoint(x: point.location.x, y: 1 - point.location.y))
            }) {
                person.joints = Self.joints(of: pose)
            }
            people.append(person)
        }
        // A face with no body found around it is still a person, such as a close selfie of a friend.
        for face in faceObservations where !people.contains(where: { $0.face != nil && $0.face == Self.topLeft(face.boundingBox) }) {
            let rect = Self.topLeft(face.boundingBox)
            guard !people.contains(where: { $0.body.contains(Self.centre(rect)) }) else { continue }
            let body = CGRect(x: rect.minX - rect.width * 0.6, y: rect.minY - rect.height * 0.3,
                              width: rect.width * 2.2, height: min(1 - rect.minY + rect.height * 0.3, rect.height * 4))
            people.append(PersonReading(body: body, face: rect, gaze: Self.gaze(of: face)))
        }
        reading.people = people.sorted { $0.body.width * $0.body.height > $1.body.width * $1.body.height }

        if let result = saliency.results?.first {
            reading.subjects = (result.salientObjects ?? [])
                .map { Self.topLeft($0.boundingBox) }
                // Things that are mostly a person are already counted as people.
                .filter { subject in !reading.people.contains { $0.body.intersection(subject).area > subject.area * 0.6 } }
                .sorted { $0.area > $1.area }
        }
        if let result = horizon.results?.first {
            // Vision measures counterclockwise in its own y-up space, which is counterclockwise on screen too.
            reading.horizonTilt = Double(result.angle)
        }
        reading.tags = Self.tags(from: classify.results ?? [])
        if reading.horizonTilt != nil && !reading.tags.contains(.sky) && !reading.tags.contains(.landscape) {
            // Vision finds "horizons" in walls and tables too; only trust them outdoors.
            if abs(reading.horizonTilt ?? 0) > 6 * .pi / 180 { reading.horizonTilt = nil }
        }
    }

    private func finish(_ reading: inout SceneReading, grey: [UInt8]) {
        if reading.tags.contains(.sky) || reading.tags.contains(.landscape) || reading.tags.contains(.sunset) {
            reading.horizonY = reading.luminance.skyLine()
        }
        reading.lines = LineFinder.lines(in: grey, width: 120, height: 160)
        reading.vanishingPoint = LineFinder.vanishingPoint(of: reading.lines)
    }

    // MARK: Vision results to viewfinder values

    /// ViewAdjustNet's output "windows": a score for each of LearnedWindow.candidates (they add up to 1).
    static func learnedWindow(from results: [VNObservation]) -> LearnedWindow? {
        let values = results.compactMap { $0 as? VNCoreMLFeatureValueObservation }
        guard let array = values.first(where: { $0.featureName == "windows" })?.featureValue.multiArrayValue else { return nil }
        return LearnedWindow(scores: (0 ..< array.count).map { array[$0].doubleValue })
    }

    private static let jointNames: [(VNHumanBodyPoseObservation.JointName, BodyJoint)] = [
        (.nose, .nose), (.leftEye, .leftEye), (.rightEye, .rightEye), (.neck, .neck),
        (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder), (.leftElbow, .leftElbow),
        (.rightElbow, .rightElbow), (.leftWrist, .leftWrist), (.rightWrist, .rightWrist), (.leftHip, .leftHip),
        (.rightHip, .rightHip), (.leftKnee, .leftKnee), (.rightKnee, .rightKnee), (.leftAnkle, .leftAnkle),
        (.rightAnkle, .rightAnkle),
    ]

    static func joints(of pose: VNHumanBodyPoseObservation) -> [BodyJoint: CGPoint] {
        var joints: [BodyJoint: CGPoint] = [:]
        for (name, joint) in jointNames {
            guard let point = try? pose.recognizedPoint(name), point.confidence > 0.3 else { continue }
            joints[joint] = CGPoint(x: point.location.x, y: 1 - point.location.y)
        }
        return joints
    }

    /// Which way a face looks, from where its nose sits in the face box: -1 left, +1 right on screen.
    static func gaze(of face: VNFaceObservation) -> Double? {
        guard let nose = face.landmarks?.nose?.normalizedPoints, !nose.isEmpty else { return nil }
        let x = nose.reduce(0) { $0 + Double($1.x) } / Double(nose.count)
        return min(1, max(-1, (x - 0.5) * 5))
    }

    static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    static func centre(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    static func tags(from results: [VNClassificationObservation]) -> Set<SceneTag> {
        var tags: Set<SceneTag> = []
        for item in results where item.confidence > 0.3 {
            let id = item.identifier
            if id.contains("sky") || id == "cloudy" || id == "outdoor" { tags.insert(.sky) }
            if id.contains("sunset") || id.contains("sunrise") { tags.insert(.sunset) }
            if id.contains("night") { tags.insert(.night) }
            if id == "people" || id == "portrait" || id == "adult" || id == "child" { tags.insert(.portrait) }
            if id.contains("landscape") || id == "mountain" || id == "sea" || id == "beach" || id == "lake" { tags.insert(.landscape) }
            if id == "structure" || id == "building" || id.contains("architecture") || id == "street" || id == "road" { tags.insert(.architecture) }
            if id == "food" { tags.insert(.food) }
        }
        return tags
    }

    // MARK: Small grey copies

    /// An upright `width` x `height` grey copy of a still image, aspect-filled like the viewfinder.
    static func grey(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 128, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            let scale = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let w = Double(image.width) * scale, h = Double(image.height) * scale
            context.draw(image, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        }
        return pixels
    }

    /// An upright grey copy from the camera's luma plane, sampled sparsely so it stays cheap.
    static func grey(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 128, count: width * height)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return pixels
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return pixels }
        let sensorWidth = CVPixelBufferGetWidthOfPlane(buffer, 0), sensorHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        // The upright picture is the sensor turned; aspect-fill it into width x height like the viewfinder.
        let uprightWidth = orientation == .right || orientation == .left ? sensorHeight : sensorWidth
        let uprightHeight = orientation == .right || orientation == .left ? sensorWidth : sensorHeight
        let scale = max(Double(width) / Double(uprightWidth), Double(height) / Double(uprightHeight))
        let offsetX = (Double(uprightWidth) * scale - Double(width)) / 2
        let offsetY = (Double(uprightHeight) * scale - Double(height)) / 2
        for y in 0 ..< height {
            for x in 0 ..< width {
                let u = Int((Double(x) + offsetX) / scale), v = Int((Double(y) + offsetY) / scale)
                let sx: Int, sy: Int
                switch orientation {
                case .right: sx = v; sy = sensorHeight - 1 - u
                case .left: sx = sensorWidth - 1 - v; sy = u
                default: sx = u; sy = v
                }
                guard sx >= 0, sy >= 0, sx < sensorWidth, sy < sensorHeight else { continue }
                var value = Int(luma[sy * stride + sx])
                if videoRange { value = min(255, max(0, (value - 16) * 255 / 219)) }
                pixels[y * width + x] = UInt8(value)
            }
        }
        return pixels
    }

    /// Histogram and a coarse brightness grid from the grey copy.
    static func luminance(grey: [UInt8], width: Int, height: Int) -> LuminanceStats {
        var stats = LuminanceStats()
        var histogram = [Double](repeating: 0, count: LuminanceStats.bins)
        var gridSum = [Double](repeating: 0, count: LuminanceStats.columns * LuminanceStats.rows)
        var gridCount = gridSum
        for y in 0 ..< height {
            for x in 0 ..< width {
                let value = Double(grey[y * width + x]) / 255
                histogram[min(LuminanceStats.bins - 1, Int(value * Double(LuminanceStats.bins)))] += 1
                let cell = (y * LuminanceStats.rows / height) * LuminanceStats.columns + x * LuminanceStats.columns / width
                gridSum[cell] += value
                gridCount[cell] += 1
            }
        }
        let total = Double(width * height)
        stats.histogram = histogram.map { $0 / total }
        stats.grid = zip(gridSum, gridCount).map { $1 > 0 ? $0 / $1 : 0.5 }
        return stats
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
