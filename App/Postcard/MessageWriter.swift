import CoreGraphics
import CoreML
import Foundation
import Vision

/// Writes a default message for a new postcard from its photo.
protocol MessageWriting: Sendable {
    func message(for photo: CGImage) -> String?
}

/// The message model (Training/message; bundled, or a downloaded update): MessageEncoder turns the photo into features, MessageDecoder
/// writes the message one character at a time. Runs on this iPhone only. The text is in Chinese, so it is
/// used only when the app's language is Chinese; Traditional Chinese gets the same text converted.
/// A photo of people gets a line about the place and the mood instead (PlaceWords), never about how they look.
final class MessageWriter: MessageWriting, @unchecked Sendable {
    /// The writer for the app's current language, or nil when there is none (another language, or no model).
    static var forCurrentLanguage: MessageWriter? {
        guard let script = chineseScript(Bundle.main.preferredLocalizations.first ?? "") else { return nil }
        let writer = MessageWriter(traditional: script == .traditional)
        return writer.isAvailable ? writer : nil
    }

    enum Script { case simplified, traditional }

    static func chineseScript(_ identifier: String) -> Script? {
        let language = Locale.Language(identifier: identifier)
        guard language.languageCode == .chinese else { return nil }
        if language.script == .hanTraditional { return .traditional }
        if let region = language.region, ["TW", "HK", "MO"].contains(region.identifier) { return .traditional }
        return .simplified
    }

    private struct Models {
        let encoder: MLModel
        let decoder: MLModel
        let sampler: MessageSampler
        /// How many drafts to write at most before taking the first usable one.
        let drafts: Int
        /// MessageSampler.guided: how hard to lean away from what the model writes for any photo (0 = off), and
        /// the memory of a plain grey photo to lean away from.
        let guidance: Float
        let plausibility: Float
        let blank: MLMultiArray?
    }

    private let traditional: Bool
    private let library: ModelLibrary
    private let lock = NSLock()
    private var models: Models??
    /// The last line taken from PlaceWords, so that the next one differs.
    private var lastPlaceLine: String?
    /// Finds out whether a photo is of people, and where it was taken; the second only when it is needed, for it takes
    /// long in a simulator. Tests put in their own.
    var isOfPeople: @Sendable (CGImage) -> Bool = { MessageWriter.showsPeople($0) }
    var setting: @Sendable (CGImage) -> PlaceWords.Setting = { MessageWriter.setting(of: $0) }

    init(traditional: Bool = false, bundle: Bundle = .main) {
        self.traditional = traditional
        library = bundle == .main ? .shared : ModelLibrary(bundle: bundle)
    }

    var isAvailable: Bool {
        library.url(for: "MessageEncoder") != nil
            && library.url(for: "MessageDecoder") != nil
            && library.url(for: "MessageVocab", withExtension: "json") != nil
    }

    func message(for photo: CGImage) -> String? {
        message(for: photo, seed: UInt64.random(in: 0 ... UInt64.max))
    }

    /// Several drafts with different seeds: the first clean one (MessageSampler.isClean) is shown. When none is clean,
    /// the first usable one is, as before.
    func message(for photo: CGImage, seed: UInt64) -> String? {
        var random = SeededRandom(seed: seed)
        if isOfPeople(photo) { return placeLine(for: setting(photo), using: &random) }
        guard let models = loadedModels(), let memory = try? encode(photo, with: models.encoder) else { return nil }
        var fallback: String?
        for _ in 0 ..< models.drafts {
            if Task.isCancelled { return nil }
            let written = try? models.sampler.generate(using: &random) { tokens in
                let photo = try self.scores(after: tokens, memory: memory, decoder: models.decoder)
                guard let blank = models.blank, models.guidance > 0 else { return photo }
                let plain = try self.scores(after: tokens, memory: blank, decoder: models.decoder)
                return MessageSampler.guided(photo, blank: plain, strength: models.guidance, plausibility: models.plausibility)
            }
            guard let text = written ?? nil else { continue }
            if MessageSampler.isClean(text) { return finished(text, photo: photo, using: &random) }
            fallback = fallback ?? text
        }
        return fallback.map { finished($0, photo: photo, using: &random) }
    }

    private func finished(_ text: String, photo: CGImage, using random: inout SeededRandom) -> String {
        PlaceWords.speaksOfPerson(text) ? placeLine(for: setting(photo), using: &random) : inScript(text)
    }

    private func placeLine(for setting: PlaceWords.Setting, using random: inout SeededRandom) -> String {
        lock.lock()
        defer { lock.unlock() }
        let line = PlaceWords.line(for: setting, after: lastPlaceLine, using: &random)
        lastPlaceLine = line
        return inScript(line)
    }

    private func inScript(_ text: String) -> String {
        guard traditional else { return text }
        return text.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) ?? text
    }

    private func loadedModels() -> Models? {
        lock.lock()
        defer { lock.unlock() }
        if let models { return models }
        let loaded = load()
        models = .some(loaded)
        return loaded
    }

    private func load() -> Models? {
        guard let encoderURL = library.url(for: "MessageEncoder"),
              let decoderURL = library.url(for: "MessageDecoder"),
              let vocabURL = library.url(for: "MessageVocab", withExtension: "json"),
              let data = try? Data(contentsOf: vocabURL),
              let vocab = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        let configuration = MLModelConfiguration()
        let params = library.params(ModelCatalog.message.id)
        configuration.computeUnits = ModelChips.units(params)
        guard let encoder = try? MLModel(contentsOf: encoderURL, configuration: configuration),
              let decoder = try? MLModel(contentsOf: decoderURL, configuration: configuration) else { return nil }
        var sampler = MessageSampler(vocab: vocab)
        sampler.temperature = Float(params.number("temperature", Double(sampler.temperature), in: 0.1 ... 2))
        sampler.topP = Float(params.number("topP", Double(sampler.topP), in: 0.05 ... 1))
        sampler.repetitionPenalty = Float(params.number("repetitionPenalty", Double(sampler.repetitionPenalty), in: 1 ... 3))
        let guidance = Float(params.number("guidance", 0.5, in: 0 ... 2))
        let blank = guidance > 0 ? Self.grey().flatMap { try? encode($0, with: encoder) } : nil
        return Models(encoder: encoder, decoder: decoder, sampler: sampler, drafts: params.whole("drafts", 6, in: 1 ... 12),
                      guidance: blank == nil ? 0 : guidance,
                      plausibility: Float(params.number("plausibility", 0.1, in: 0.001 ... 1)), blank: blank)
    }

    /// A plain mid-grey square: what the model writes for it is what it would write for any photo.
    static func grey(side: Int = 224) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    /// The centre square of the photo, as the model was trained.
    private func encode(_ photo: CGImage, with encoder: MLModel) throws -> MLMultiArray {
        guard let constraint = encoder.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else {
            throw CocoaError(.featureUnsupported)
        }
        let image = try MLFeatureValue(cgImage: photo, constraint: constraint,
                                       options: [.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue])
        let output = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": image]))
        guard let memory = output.featureValue(for: "memory")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        return memory
    }

    private func scores(after tokens: [Int], memory: MLMultiArray, decoder: MLModel) throws -> [Float] {
        let input = try MLMultiArray(shape: [1, NSNumber(value: MessageSampler.maxTokens)], dataType: .int32)
        for slot in 0 ..< MessageSampler.maxTokens {
            input[slot] = NSNumber(value: slot < tokens.count ? tokens[slot] : MessageSampler.pad)
        }
        let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "memory": MLFeatureValue(multiArray: memory), "tokens": MLFeatureValue(multiArray: input),
        ]))
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        return Self.row(tokens.count - 1, of: logits)
    }

    /// Scores at one position of a [1, 64, vocab] output.
    static func row(_ position: Int, of logits: MLMultiArray) -> [Float] {
        let count = logits.shape[2].intValue
        let start = position * logits.strides[1].intValue
        let step = logits.strides[2].intValue
        switch logits.dataType {
        case .float32:
            return logits.withUnsafeBufferPointer(ofType: Float.self) { values in
                (0 ..< count).map { values[start + $0 * step] }
            }
        #if arch(arm64)
        case .float16:
            return logits.withUnsafeBufferPointer(ofType: Float16.self) { values in
                (0 ..< count).map { Float(values[start + $0 * step]) }
            }
        #endif
        default:
            return (0 ..< count).map { logits[[0, NSNumber(value: position), NSNumber(value: $0)]].floatValue }
        }
    }
}

/// Reading the photo with Apple's Vision models on this iPhone. Each request runs on its own, so that one that fails
/// does not take the other with it.
extension MessageWriter {
    static func showsPeople(_ photo: CGImage) -> Bool {
        let handler = VNImageRequestHandler(cgImage: photo, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        try? handler.perform([faces])
        if PlaceWords.isOfPeople(faces: (faces.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox), bodies: []) {
            return true
        }
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = false
        try? handler.perform([bodies])
        return PlaceWords.isOfPeople(faces: [], bodies: (bodies.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox))
    }

    static func setting(of photo: CGImage) -> PlaceWords.Setting {
        let classes = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: photo, options: [:]).perform([classes])
        let tags = SceneReader.tags(from: classes.results ?? [])
        if tags.contains(.night) { return .night }
        return tags.isDisjoint(with: [.sky, .landscape, .sunset]) ? .anywhere : .outdoors
    }
}
