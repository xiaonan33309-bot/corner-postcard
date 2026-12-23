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
    }

    private let traditional: Bool
    private let library: ModelLibrary
    private let lock = NSLock()
    private var models: Models??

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

    /// A few tries with different seeds, in case one draw stops mid-sentence.
    func message(for photo: CGImage, seed: UInt64) -> String? {
        guard let models = loadedModels(), let memory = try? encode(photo, with: models.encoder) else { return nil }
        var random = SeededRandom(seed: seed)
        for _ in 0 ..< 4 {
            if Task.isCancelled { return nil }
            let written = try? models.sampler.generate(using: &random) { tokens in
                try self.scores(after: tokens, memory: memory, decoder: models.decoder)
            }
            if let text = written ?? nil {
                guard traditional else { return text }
                return text.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) ?? text
            }
        }
        return nil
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
        return Models(encoder: encoder, decoder: decoder, sampler: sampler)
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
