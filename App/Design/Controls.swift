import SwiftUI

/// Presses sink a little and come back on a short spring, so every tap is felt before anything else moves.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// The one solid button on a screen: dusk blue with white words, for the action the screen is for.
struct PrimaryButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: systemImage).font(.system(size: 16, weight: .light)) }
                .font(Quiet.body(16.5, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Quiet.dusk, in: Capsule())
                .shadow(color: Quiet.dusk.opacity(0.28), radius: 14, y: 7)
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }
}

/// A classic camera shutter: white ring, white disc and the word 拍照 underneath.
struct ShutterButton: View {
    var enabled = true
    let action: () -> Void
    @State private var pulse = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 4).frame(width: 82, height: 82)
                    Circle().fill(.white).frame(width: 66, height: 66)
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1)
                        .frame(width: 82, height: 82)
                        .scaleEffect(pulse ? 1.22 : 1)
                        .opacity(pulse ? 0 : 0.8)
                }
                Text("拍照")
                    .font(Typeface.kaiScaled(14, relativeTo: .callout))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .disabled(!enabled)
        .accessibilityLabel(Text("拍照"))
        .accessibilityIdentifier("shutter")
        .onAppear {
            withAnimation(.easeOut(duration: 2.4).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
