import SwiftUI

// AI 构图's words and panels under the viewfinder: what it found, how it framed the picture, the camera settings
// it applied, step by step. Nothing is drawn on the picture itself. Sky blue marks framing, green means framed.

enum CoachInk {
    static let target = Color(red: 0.56, green: 0.83, blue: 1.0)
    static let good = Color(red: 0.61, green: 0.91, blue: 0.71)
}

// MARK: Words

extension CompositionRecipe {
    var title: String {
        switch self {
        case .thirds: return String(localized: "三分构图")
        case .leadRoom: return String(localized: "视线留白")
        case .centred: return String(localized: "居中构图")
        case .vanishingCentre: return String(localized: "消失点居中")
        case .vanishingThird: return String(localized: "消失点三分")
        case .skyTwoThirds: return String(localized: "天空占三分之二")
        case .groundTwoThirds: return String(localized: "地面占三分之二")
        case .groupCentred: return String(localized: "合影居中")
        case .learned: return String(localized: "获奖照片取景")
        }
    }
}

extension Double {
    /// Degrees and other small numbers with at most one decimal: "2.5", "3".
    var oneDecimal: String { formatted(.number.precision(.fractionLength(0 ... 1))) }
}

extension CameraNote {
    var title: String {
        switch kind {
        case .focus: return String(localized: "对焦")
        case .exposure: return String(localized: "曝光")
        case .whiteBalance: return String(localized: "色温")
        case .contrast: return String(localized: "对比度")
        case .colour: return String(localized: "色彩")
        case .shadows: return String(localized: "暗部")
        }
    }

    var systemImage: String {
        switch kind {
        case .focus: return "scope"
        case .exposure: return "sun.max"
        case .whiteBalance: return "thermometer.sun"
        case .contrast: return "circle.lefthalf.filled"
        case .colour: return "paintpalette"
        case .shadows: return "moon.haze"
        }
    }

    var valueText: String? {
        switch kind {
        case .exposure: return (value >= 0 ? "+" : "−") + abs(value).formatted(.number.precision(.fractionLength(1))) + " EV"
        case .whiteBalance: return "\(Int(value))K"
        case .contrast, .colour, .shadows: return "+" + value.formatted(.percent.precision(.fractionLength(0)))
        case .focus: return nil
        }
    }

    var reasonText: String {
        switch reason {
        case .focusEyes: return String(localized: "对焦到眼睛，人像最要紧的是眼睛清楚")
        case .focusFaces: return String(localized: "对焦到大家的脸")
        case .focusSubject: return String(localized: "对焦到主体")
        case .focusDistance: return String(localized: "对焦到远处，近处到远处都清楚")
        case .backlit: return String(localized: "逆光，脸偏暗，提亮到看得清")
        case .protectSky: return String(localized: "压一点曝光，保住天空和云")
        case .nightMood: return String(localized: "夜景稍压暗，保留氛围，噪点更少")
        case .keepWarmLight: return String(localized: "锁住色温，留住晚霞的暖色")
        case .flatScene: return String(localized: "画面发灰，加对比度")
        case .crispLines: return String(localized: "加一点对比度，线条更清楚")
        case .gentleSkin: return String(localized: "对比度只加一点，皮肤保持柔和")
        case .richerSky: return String(localized: "天空颜色更饱满")
        case .richerColour: return String(localized: "颜色更饱满")
        case .naturalSkin: return String(localized: "颜色微调，肤色保持自然")
        case .liftShadows: return String(localized: "提亮暗部，脸上的细节回来")
        }
    }
}

// MARK: Drawn over the picture

/// Shows the camera's whole frame turned, moved and zoomed to `framing`, so the viewfinder shows exactly the
/// picture AI 构图 will keep. The view it is on must be clipped to the viewfinder.
struct FramingEffect: ViewModifier {
    let framing: Framing

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            content
                .frame(width: size.width, height: size.height)
                .offset(x: (0.5 - framing.centre.x) * size.width, y: (0.5 - framing.centre.y) * size.height)
                .rotationEffect(.degrees(framing.angle))
                .scaleEffect(1 / max(framing.scale, 0.1))
        }
    }
}

extension ShotIntent {
    /// What AI 构图 found, for the line under the viewfinder.
    var found: String {
        switch self {
        case .person: return String(localized: "人物")
        case .group: return String(localized: "合影")
        case .scenery: return String(localized: "风景")
        case .street: return String(localized: "街道建筑")
        case .subject: return String(localized: "你点的主体")
        }
    }
}

// MARK: The line under the viewfinder

/// One line under the viewfinder, on a dark band so it reads over any sky: what AI 构图 found and what it did,
/// or the usual camera hint when it is off.
struct CoachLine: View {
    @ObservedObject var session: ShotCoachSession
    let idleHint: LocalizedStringKey
    /// AI 构图 has a picture to read (the back camera, or the sample street).
    let active: Bool
    /// The person holds the viewfinder to see the picture before AI 构图 framed it.
    var original = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            content
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.6))
        .padding(.horizontal, 12)
        .animation(Motion.settle, value: session.state)
    }

    @ViewBuilder private var content: some View {
        Group { states }
            .id(lineKey)
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }

    /// One state shows at a time, so two lines never cross-fade over each other.
    private var lineKey: String {
        guard active, session.isOn else { return "idle" }
        if original { return "original" }
        switch session.state {
        case .locked: return "locked"
        case .framing: return "framing"
        default: return "reading"
        }
    }

    @ViewBuilder private var states: some View {
        if !active || !session.isOn {
            Text(idleHint)
                .font(Typeface.kaiScaled(13.5, relativeTo: .footnote))
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else if original && session.revealing {
            badge("rectangle.dashed", .white)
            Text("先看原画面，马上换回 AI 调好的")
                .font(Typeface.kaiScaled(14, relativeTo: .callout))
        } else if original {
            badge("rectangle.dashed", .white)
            Text("原画面：AI 调整前的样子，松手回到调好的画面")
                .font(Typeface.kaiScaled(14, relativeTo: .callout))
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("coach-original")
            Spacer(minLength: 0)
        } else {
            switch session.state {
            case .locked:
                badge("checkmark", CoachInk.good)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 已调好，按快门").font(Typeface.kaiScaled(16.5, relativeTo: .headline))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(doneText)
                        .font(Typeface.kaiScaled(12.5, relativeTo: .caption))
                        .lineLimit(1).minimumScaleFactor(0.55)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("coach-ready")
            case .framing:
                badge("viewfinder", CoachInk.target)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 正在取景").font(Typeface.kaiScaled(16.5, relativeTo: .headline))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(changeText)
                        .font(Typeface.kaiScaled(12.5, relativeTo: .caption))
                        .lineLimit(1).minimumScaleFactor(0.55)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("coach-framing")
            default:
                badge("sparkle.magnifyingglass", .white)
                Text("AI 正在找最值得拍的…")
                    .font(Typeface.kaiScaled(15, relativeTo: .callout))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityIdentifier("coach-reading")
            }
            Spacer(minLength: 0)
        }
    }

    private func badge(_ symbol: String, _ ink: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.navy)
            .frame(width: 28, height: 28)
            .background(ink, in: Circle())
    }

    /// What it found and how it framed it: "人物 · 三分构图 · 放大 1.4× · 拉正 2.5°".
    private var framingParts: [String] {
        var parts: [String] = []
        if let intent = session.intent { parts.append(intent.found) }
        if let recipe = session.change.placed { parts.append(recipe.title) }
        if let zoom = session.change.zoom { parts.append(String(localized: "放大 \(zoom.formatted(.number.precision(.fractionLength(1))))×")) }
        if let level = session.change.levelled { parts.append(String(localized: "拉正 \(level.oneDecimal)°")) }
        return parts
    }

    private var changeText: String {
        framingParts.joined(separator: " · ")
    }

    private var doneText: String {
        let settings = session.appliedNotes.map { note in [note.title, note.valueText].compactMap { $0 }.joined(separator: " ") }
        let parts = framingParts + settings
        return parts.isEmpty ? String(localized: "按住画面看原画面") : parts.joined(separator: " · ")
    }
}

/// A square focus mark that settles in, with the exposure bias as a small sun beside it.
struct FocusMark: View {
    let active: Bool
    let exposure: Double

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(CameraInk.yellow, lineWidth: 1.2)
                .frame(width: 58, height: 58)
                .scaleEffect(active ? 1 : 0.86)
                .opacity(active ? 1 : 0.55)
            if exposure != 0 {
                VStack(spacing: 3) {
                    Image(systemName: "sun.max.fill").font(.system(size: 10))
                    Capsule().fill(CameraInk.yellow).frame(width: 1.2, height: 26)
                        .overlay(alignment: .center) {
                            Circle().fill(CameraInk.yellow).frame(width: 6, height: 6)
                                .offset(y: -CGFloat(exposure) * 10)
                        }
                }
                .foregroundStyle(CameraInk.yellow)
                .offset(x: 42)
                .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 2)
        .animation(Motion.settle, value: active)
        .animation(Motion.assist, value: exposure)
    }
}

// MARK: The adjustment, step by step

extension AdjustStep {
    var title: String {
        switch self {
        case .found: return String(localized: "识别")
        case .level: return String(localized: "拉正")
        case .frame: return String(localized: "取景")
        case .focus: return String(localized: "对焦")
        case .exposure: return String(localized: "曝光")
        case .colour: return String(localized: "色彩")
        }
    }

    var systemImage: String {
        switch self {
        case .found: return "sparkle.magnifyingglass"
        case .level: return "level"
        case .frame: return "crop"
        case .focus: return "scope"
        case .exposure: return "sun.max"
        case .colour: return "paintpalette"
        }
    }

    /// What it set, in numbers and marks only, so it never wraps in any language: "1.4×", "−0.3", "5200K +8 +20".
    var value: String {
        switch self {
        case .found: return "AI"
        case let .level(degrees): return abs(degrees).oneDecimal + "°"
        case let .frame(zoom, _):
            return zoom.map { $0.formatted(.number.precision(.fractionLength(1))) + "×" } ?? "1.0×"
        case .focus: return "AF"
        case let .exposure(bias, _): return RulerDial.ev(bias)
        case let .colour(notes):
            let parts = notes.compactMap(\.valueText)
            return parts.isEmpty ? "AWB" : parts.joined(separator: "  ")
        }
    }

    /// What it did, in a few words (VoiceOver).
    var detail: String {
        switch self {
        case let .found(intent):
            return String(localized: "找到最值得拍的：\(intent.found)")
        case let .level(degrees):
            return String(localized: "画面歪了 \(abs(degrees).oneDecimal)°，自动拉正")
        case let .frame(zoom, recipe):
            let rule = recipe?.title ?? String(localized: "构图")
            if let zoom { return String(localized: "放大 \(zoom.formatted(.number.precision(.fractionLength(1))))×，按\(rule)放好") }
            return String(localized: "按\(rule)放好")
        case let .focus(_, note):
            return note?.reasonText ?? String(localized: "对焦到主体")
        case let .exposure(bias, note):
            let value = (bias >= 0 ? "+" : "−") + abs(bias).formatted(.number.precision(.fractionLength(1))) + " EV"
            return [value, note?.reasonText].compactMap { $0 }.joined(separator: " · ")
        case let .colour(notes):
            let parts = notes.map { [$0.title, $0.valueText].compactMap { $0 }.joined(separator: " ") }
            return parts.isEmpty ? String(localized: "调好颜色和对比度") : parts.joined(separator: " · ")
        }
    }
}

/// AI 构图 adjusting in front of the person, in the panel under the viewfinder (nothing goes on the picture): the
/// steps along the top with the current one lit, what it is doing in words, and the instrument for it, moving in
/// step with the change on the picture.
struct AdjustPanel: View {
    @ObservedObject var session: ShotCoachSession

    var body: some View {
        VStack(spacing: 6) {
            if let step = session.step {
                HStack(spacing: 12) {
                    // Icon and value only: the same in every language.
                    HStack(spacing: 6) {
                        Image(systemName: step.systemImage)
                            .font(.system(size: 14, weight: .bold))
                        Text(verbatim: step.value)
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .foregroundStyle(CameraInk.yellow)
                    .frame(minWidth: 64, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: step.detail))
                    .accessibilityIdentifier("coach-step")
                    instrument(for: step)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                .frame(height: 52)
                .id(step.stage)
                .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .trailing)), removal: .opacity))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.6))
        .padding(.horizontal, 12)
        .animation(Motion.settle, value: session.step)
    }

    @ViewBuilder private func instrument(for step: AdjustStep) -> some View {
        switch step {
        case let .found(intent):
            FoundInstrument(title: intent.found)
        case let .level(angle):
            // The picture turns by `angle` to come level, so it starts that far off.
            LevelInstrument(from: -angle)
        case let .frame(zoom, _):
            HStack(spacing: 10) {
                if let zoom { ZoomInstrument(to: zoom, width: 110) }
                if let from = session.advice?.keyPoint, let to = session.advice?.target {
                    PlaceInstrument(from: from, to: to)
                }
            }
        case let .focus(point, _):
            FocusInstrument(point: point)
        case let .exposure(bias, _):
            ExposureInstrument(to: bias)
        case let .colour(notes):
            ColourInstrument(notes: notes)
        }
    }
}

extension View {
    /// The look AI 构图 will give the photo, on the live picture.
    func liveLook(_ look: ToneLook) -> some View {
        self
            .contrast(1 + look.contrast)
            .saturation(1 + look.vibrance * 0.6)
            .brightness(look.shadows * 0.04 - look.highlights * 0.03)
    }
}
