import SwiftUI

/// 安静的纸面: the app's look since the 街角地图 redesign. Mist-white pages, white cards with soft shadows, ink text,
/// one dusk-blue button per screen, thin serif titles and light numerals. Only the camera is black, and only the
/// camera and the drawing screen show a picture edge to edge.
enum Quiet {
    static let mist = Color(red: 0.949, green: 0.941, blue: 0.922)          // #F2F0EB
    static let card = Color.white
    static let ink = Color(red: 0.118, green: 0.133, blue: 0.157)           // #1E2228
    static let secondary = Color(red: 0.118, green: 0.133, blue: 0.157).opacity(0.56)
    static let faint = Color(red: 0.118, green: 0.133, blue: 0.157).opacity(0.32)
    static let rule = Color(red: 0.118, green: 0.133, blue: 0.157).opacity(0.08)
    /// 暮蓝: the one solid button of a screen.
    static let dusk = Color(red: 0.204, green: 0.251, blue: 0.353)          // #34405A
    static let paper = Color(red: 0.984, green: 0.973, blue: 0.945)         // #FBF8F1
    static let postmark = Color(red: 0.659, green: 0.271, blue: 0.227)      // #A8453A
    static let green = Color(red: 0.310, green: 0.478, blue: 0.290)         // #4F7A4A
    static let cameraYellow = Color(red: 0.949, green: 0.824, blue: 0.478)  // #F2D27A
    /// The light map: land and water.
    static let land = Color(red: 0.933, green: 0.922, blue: 0.894)          // #EEEBE4
    static let water = Color(red: 0.851, green: 0.890, blue: 0.918)         // #D9E3EA

    static let radius: CGFloat = 20

    /// Thin serif titles.
    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .light, design: .serif) }
    /// Light, wide numerals for counts and distances.
    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .ultraLight).monospacedDigit() }
    /// Traveller numbers and coordinates.
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
    /// Small body text and buttons.
    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
}

extension View {
    /// A white card with the soft shadow every panel uses.
    func quietCard(radius: CGFloat = Quiet.radius, inset: CGFloat = 0) -> some View {
        self.padding(inset)
            .background(Quiet.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: Quiet.ink.opacity(0.07), radius: 18, y: 8)
            .shadow(color: Quiet.ink.opacity(0.04), radius: 2, y: 1)
    }

    /// Pictures are toned down a little so the generated look sits quietly on the paper.
    func quietPicture() -> some View {
        self.saturation(0.86).contrast(0.97)
    }
}

/// A wide-tracked English line over a title: WELCOME, STREET CORNER.
struct Eyebrow: View {
    let text: String

    var body: some View {
        Text(verbatim: text.uppercased())
            .font(.system(size: 10.5, weight: .medium))
            .tracking(2.6)
            .foregroundStyle(Quiet.secondary)
            .lineLimit(1)
    }
}

/// The one solid button of a screen: dusk blue with white words.
struct DuskButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    var trailingArrow = false
    var enabled = true
    /// Working on it: a spinner in place of the icon.
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white) }
                if let systemImage, !busy { Image(systemName: systemImage).font(.system(size: 16, weight: .light)) }
                Text(title).font(Quiet.body(16.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                if trailingArrow { Image(systemName: "arrow.right").font(.system(size: 14, weight: .light)) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Quiet.dusk, in: Capsule())
            .shadow(color: Quiet.dusk.opacity(0.28), radius: 14, y: 7)
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .disabled(!enabled)
    }
}

/// A second action: white capsule with ink words.
struct GhostButton: View {
    let title: LocalizedStringKey
    var systemImage: String?
    var tint: Color = Quiet.ink
    /// The same size and lettering as the solid button above it.
    var tall = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 15, weight: .light)) }
                Text(title).font(tall ? Quiet.body(16.5, weight: .medium) : Quiet.body(15)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: tall ? 54 : 48)
            .background(Quiet.card, in: Capsule())
            .overlay(Capsule().strokeBorder(tall ? Quiet.dusk.opacity(0.22) : Quiet.rule, lineWidth: 1))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }
}

/// A round white icon button: back, close, locate, share.
struct RoundIconButton: View {
    let systemImage: String
    var size: CGFloat = 40
    var tint: Color = Quiet.ink
    var filled = false
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.4, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(filled ? .white : tint)
                .frame(width: size, height: size)
                .background(filled ? AnyShapeStyle(Quiet.dusk) : AnyShapeStyle(Quiet.card), in: Circle())
                .overlay(Circle().strokeBorder(Quiet.ink.opacity(filled ? 0 : 0.06), lineWidth: 0.6))
                .shadow(color: Quiet.ink.opacity(0.08), radius: 10, y: 4)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text(label))
    }
}

/// The way out of every page and sheet: always at the top left, always with its word on it. Pages name the screen they
/// go back to ("地图", "打卡册"); sheets say 关闭.
struct WayOut: View {
    var title: LocalizedStringKey = "关闭"
    var systemImage = "xmark"
    let action: () -> Void

    /// Back to the screen under this one.
    static func back(_ title: LocalizedStringKey, action: @escaping () -> Void) -> WayOut {
        WayOut(title: title, systemImage: "chevron.left", action: action)
    }

    var body: some View {
        Button(action: action) {
            Label { Text(title).lineLimit(1) } icon: { Image(systemName: systemImage).font(.system(size: 13, weight: .regular)) }
                .font(Quiet.body(15))
                .foregroundStyle(Quiet.ink)
                .fixedSize()
                .padding(.horizontal, 15)
                .frame(minHeight: 42)
                .background(Quiet.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Quiet.ink.opacity(0.06), lineWidth: 0.6))
                .shadow(color: Quiet.ink.opacity(0.08), radius: 10, y: 4)
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

/// The traveller's round initial stamp: the first letter of the nickname in a ring.
struct InitialStamp: View {
    let nickname: String
    var size: CGFloat = 34
    var tint: Color = Quiet.dusk

    var body: some View {
        Text(verbatim: TravellerName.initial(of: nickname))
            .font(Typeface.kai(size * 0.46))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Circle().fill(Quiet.paper))
            .overlay(Circle().strokeBorder(tint.opacity(0.85), lineWidth: 1.2))
            .overlay(Circle().strokeBorder(tint.opacity(0.35), lineWidth: 0.6).padding(3))
            .accessibilityHidden(true)
    }
}

/// A one-line toast on the paper look.
struct QuietToast: View {
    let text: LocalizedStringKey
    var systemImage = "checkmark.circle.fill"

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(Quiet.body(14.5))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 11)
            .background(Quiet.ink.opacity(0.88), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .allowsHitTesting(false)
    }
}

/// Every icon in the paper screens: a thin SF Symbol in dusk blue, two-tone where the symbol has layers, sitting on
/// a pale round plate with a hairline rim, so icons read as one set instead of loose line drawings.
struct QuietGlyph: View {
    let systemImage: String
    var size: CGFloat = 16
    var plate: CGFloat? = 36
    var tint: Color = Quiet.dusk

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size, weight: .light))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: plate ?? size * 1.5, height: plate ?? size * 1.5)
            .background {
                if plate != nil {
                    Circle().fill(tint.opacity(0.07))
                        .overlay(Circle().strokeBorder(tint.opacity(0.10), lineWidth: 0.6))
                }
            }
    }
}
