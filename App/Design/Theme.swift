import SwiftUI
import UIKit

/// The part of the day a postcard was made in, by the clock.
enum SkyTime: String, CaseIterable, Identifiable, Codable {
    case dawn, day, dusk, night

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .dawn: return "晨"
        case .day: return "昼"
        case .dusk: return "暮"
        case .night: return "夜"
        }
    }

    var titleResource: LocalizedStringResource {
        switch self {
        case .dawn: return "晨"
        case .day: return "昼"
        case .dusk: return "暮"
        case .night: return "夜"
        }
    }

    static func at(_ date: Date, calendar: Calendar = .current) -> SkyTime {
        switch calendar.component(.hour, from: date) {
        case 5 ..< 8: return .dawn
        case 8 ..< 16: return .day
        case 16 ..< 19: return .dusk
        default: return .night
        }
    }
}

/// Bundled SIL OFL typefaces (see Resources/Fonts). Each falls back to the system font if a face is missing.
enum Typeface {
    /// Corner Kai, a subset of LXGW WenKai Screen (ci/subset_kai_font.py): a warm, hand-written Kai face for
    /// messages and Chinese labels. Rare characters it leaves out are drawn in the system font.
    static func kai(_ size: CGFloat) -> Font { .custom("Corner Kai", fixedSize: size) }
    static func kaiScaled(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Corner Kai", size: size, relativeTo: style)
    }
    /// Mrs Saint Delafield: a copperplate script for signatures.
    static func signature(_ size: CGFloat) -> Font { .custom("Mrs Saint Delafield", fixedSize: size) }
    /// Cormorant Garamond: dates and small Latin lines.
    static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let font = Font.custom("Cormorant Garamond", fixedSize: size).weight(.medium)
        return italic ? font.italic() : font
    }
    /// Oswald: condensed numerals for tickets and the postmark date plate.
    static func numerals(_ size: CGFloat) -> Font { .custom("Oswald", fixedSize: size).weight(.medium) }
}

enum Palette {
    static let paper = Color(red: 0.984, green: 0.973, blue: 0.949)
    static let ink = Color(red: 0.165, green: 0.184, blue: 0.271)
    static let navy = Color(red: 0.114, green: 0.165, blue: 0.322)
    static let postRed = Color(red: 0.722, green: 0.196, blue: 0.227)
    static let postBlue = Color(red: 0.169, green: 0.247, blue: 0.549)
    static let ticketRed = Color(red: 0.635, green: 0.251, blue: 0.184)
    static let muted = Color(red: 0.545, green: 0.518, blue: 0.463)
}

/// Motion used across the app, tuned so every response settles quickly and never bounces twice.
enum Motion {
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.72)
    static let settle = Animation.spring(response: 0.48, dampingFraction: 0.82)
    static let reveal = Animation.spring(response: 0.75, dampingFraction: 0.86)
    static let stamp = Animation.spring(response: 0.32, dampingFraction: 0.55)
    /// AI composition: slow and steady, like a camera operator easing the frame into place.
    static let assist = Animation.spring(response: 1.0, dampingFraction: 0.9)
}

extension AnyTransition {
    /// Lets touches through from the moment a view starts to go: a popup that is still fading out must not swallow
    /// the tap on the button behind it.
    static let letsTouchesThrough = AnyTransition.modifier(active: TouchGate(open: false), identity: TouchGate(open: true))
    static let fade = AnyTransition.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .letsTouchesThrough))
}

private struct TouchGate: ViewModifier {
    let open: Bool
    func body(content: Content) -> some View { content.allowsHitTesting(open) }
}

extension View {
    /// Places a view at design coordinates inside a top-leading ZStack.
    func place(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat? = nil, _ height: CGFloat? = nil,
               alignment: Alignment = .topLeading) -> some View {
        frame(width: width, height: height, alignment: alignment)
            .offset(x: x, y: y)
    }
}

/// The width of the window the app is shown in (UIScreen.main is deprecated since iOS 16).
enum WindowSize {
    @MainActor static var width: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        return scene?.screen.bounds.width ?? 390
    }

    @MainActor static var height: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        return scene?.screen.bounds.height ?? 844
    }
}
