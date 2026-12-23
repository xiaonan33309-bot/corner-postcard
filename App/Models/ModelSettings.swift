import CoreML
import Foundation

/// Numbers that come with a model pack in the update manifest, or are sent later for the version in use
/// (ModelManifest.Settings), so a model can be tuned, moved to other chips or switched off without a new build and
/// without downloading it again. Every number has the app's own value as its default and is kept within safe limits.
/// ci/models/README.md lists them all.
extension [String: Double] {
    func number(_ key: String, _ fallback: Double, in range: ClosedRange<Double>) -> Double {
        guard let value = self[key], value.isFinite else { return fallback }
        return Swift.min(range.upperBound, Swift.max(range.lowerBound, value))
    }

    func whole(_ key: String, _ fallback: Int, in range: ClosedRange<Int>) -> Int {
        Int(number(key, Double(fallback), in: Double(range.lowerBound) ... Double(range.upperBound)))
    }

    /// A switch: 1 is on and 0 is off.
    func isOn(_ key: String, _ fallback: Bool) -> Bool {
        self[key].map { $0 >= 1 } ?? fallback
    }
}

/// Which chips a model may use, in the order to try them.
enum ModelChips {
    /// The order is a number whose digits are MLComputeUnits' own: 1 = processor and graphics chip, 2 = all,
    /// 3 = processor and Neural Engine, 0 = processor only. 21 (all, then without the Neural Engine) is the default.
    static let standard = 21

    static func order(_ params: [String: Double], key: String = "chips") -> [MLComputeUnits] {
        let digits = String(params.whole(key, standard, in: 0 ... 9999)).compactMap(\.wholeNumberValue)
        var order: [MLComputeUnits] = []
        for units in digits.filter({ $0 <= 3 }).compactMap({ MLComputeUnits(rawValue: $0) }) where !order.contains(units) {
            order.append(units)
        }
        return order.isEmpty ? [.all, .cpuAndGPU] : order
    }

    /// The chips to use: those found to work when the model was installed, as long as they are still wanted.
    static func units(_ params: [String: Double], key: String = "chips", found: String? = nil) -> MLComputeUnits {
        let order = order(params, key: key)
        if let found, let raw = params[found], let units = MLComputeUnits(rawValue: Int(raw)), order.contains(units) { return units }
        return order[0]
    }
}

/// What a pack may change about the finished drawing.
struct DrawingFinish: Sendable, Equatable {
    var contrast = 1.0
    var saturation = 1.0
    var brightness = 0.0
    /// Enlarge with the sharpening model.
    var sharpens = true

    init(_ params: [String: Double] = [:]) {
        contrast = params.number("contrast", 1, in: 0.5 ... 1.5)
        saturation = params.number("saturation", 1, in: 0 ... 2)
        brightness = params.number("brightness", 0, in: -0.3 ... 0.3)
        sharpens = params.isOn("sharpen", true)
    }

    var changesColour: Bool { contrast != 1 || saturation != 1 || brightness != 0 }
}
