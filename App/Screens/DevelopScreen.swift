import SwiftUI

/// While the picture is drawn: the photo fills the screen and colour sweeps across it from grey as the drawing
/// advances, under a moving band of light and drifting motes. The percentage and a thin progress line sit on the
/// picture; one wide glass 取消 at the bottom. When the anime picture arrives it is wiped in from left to right.
struct DevelopScreen: View {
    @EnvironmentObject private var model: AppModel
    let photo: UIImage
    @State private var sweep: CGFloat = -0.3
    @State private var reveal: CGFloat = 0
    /// Waiting for a while already: say why.
    @State private var slow = false
    @State private var saved = false
    @State private var working = false

    private var percent: Int { Int((model.finishedArt == nil ? model.progress : 1) * 100) }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                picture(size: proxy.size)
                LinearGradient(colors: [.black.opacity(0.35), .clear, .clear, .black.opacity(0.62)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "DRAWING")
                        .font(.system(size: 10.5, weight: .medium)).tracking(2.6)
                        .opacity(0.8)
                    Spacer()
                    if model.failedShot == nil {
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(verbatim: "\(percent)")
                                .font(.system(size: 76, weight: .ultraLight).monospacedDigit())
                                .contentTransition(.numericText())
                                .animation(.easeOut(duration: 0.3), value: percent)
                            Text(verbatim: "%").font(.system(size: 26, weight: .ultraLight))
                        }
                    }
                    Text(stepTitle)
                        .font(Typeface.kai(18))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.3), value: stepTitle)
                    if model.failedShot == nil { progressLine.padding(.top, 16) }
                    if let shot = model.failedShot {
                        failure(shot).padding(.top, 26)
                    } else { Button {
                        model.cancelDeveloping()
                    } label: {
                        Text("取消")
                            .font(Quiet.body(17))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 26)
                    .opacity(model.finishedArt == nil ? 1 : 0)
                    .allowsHitTesting(model.finishedArt == nil)
                    .accessibilityIdentifier("develop-cancel") }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.top, proxy.safeAreaInsets.top + 12)
                .padding(.bottom, proxy.safeAreaInsets.bottom + 18)
                .accessibilityElement(children: .contain)
                .accessibilityValue(Text("\(percent)%"))
            }
            .ignoresSafeArea()
        }
        // Nothing to touch once the drawing is there: this page fades out over the new postcard, and must not take the
        // first tap on its buttons.
        .allowsHitTesting(model.finishedArt == nil)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { sweep = 1.3 }
        }
        // The drawing stops with the screen, so it does not lock by itself meanwhile.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task(id: model.failedShot) {
            slow = false
            saved = false
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled { slow = true }
        }
        .sensoryFeedback(.success, trigger: model.finishedArt != nil)
        .sensoryFeedback(.error, trigger: model.failedShot != nil) { _, failed in failed }
    }

    /// The drawing failed; the photo did not go anywhere. Draw it again, keep the photo, or drop it.
    private func failure(_ shot: PendingShot) -> some View {
        VStack(spacing: 12) {
            Button { model.redraw(shot) } label: {
                Label("再画一次", systemImage: "arrow.clockwise")
                    .font(Quiet.body(17, weight: .medium))
                    .foregroundStyle(Quiet.ink)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(PressableStyle(scale: 0.97))
            .accessibilityIdentifier("develop-retry")
            HStack(spacing: 12) {
                glassButton(saved ? "已存到相册" : "存原图", identifier: "develop-save-photo") {
                    working = true
                    Task {
                        saved = await model.savePhoto(of: shot)
                        working = false
                    }
                }
                .disabled(saved || working)
                glassButton("不要了", identifier: "develop-drop") { model.cancelDeveloping() }
            }
        }
    }

    private func glassButton(_ title: LocalizedStringKey, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Quiet.body(15))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier(identifier)
    }

    private func picture(size: CGSize) -> some View {
        ZStack {
            FilledImage(image: photo)
                .saturation(0)
                .blur(radius: CGFloat(4 * (1 - model.progress)))
            // Colour comes in from the left as far as the drawing has got.
            FilledImage(image: photo)
                .mask(alignment: .leading) {
                    LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.85),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: size.width * (CGFloat(model.progress) * 1.15 + 0.02))
                        .animation(.easeOut(duration: 0.5), value: model.progress)
                }
            LightBand(position: sweep)
                .blendMode(.screen)
                .allowsHitTesting(false)
            if let art = model.finishedArt {
                FilledImage(image: art)
                    .mask {
                        GeometryReader { proxy in
                            LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.82),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: proxy.size.width * 1.25)
                                .offset(x: proxy.size.width * (reveal * 1.25 - 1.25))
                        }
                    }
                    .onAppear { withAnimation(.easeInOut(duration: 0.95)) { reveal = 1 } }
            }
            Motes().allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private var progressLine: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white)
                    .frame(width: max(4, proxy.size.width * CGFloat(model.finishedArt == nil ? model.progress : 1)))
                    .animation(.easeOut(duration: 0.4), value: model.progress)
            }
        }
        .frame(height: 2)
    }

    private var stepTitle: LocalizedStringKey {
        if model.finishedArt != nil { return "画好了" }
        if model.failedShot != nil { return "这次没画成，照片还在" }
        if slow, model.progress < 0.7 { return "第一次会慢一点，正在准备" }
        switch model.progress {
        case ..<0.25: return "铺开天空"
        case ..<0.55: return "描出线条"
        case ..<0.85: return "铺上颜色"
        default: return "盖上邮戳"
        }
    }
}

/// A soft diagonal band of light that moves across the photo.
struct LightBand: View {
    let position: CGFloat

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 0.45)
                .rotationEffect(.degrees(18))
                .frame(height: proxy.size.height * 1.6)
                .offset(x: proxy.size.width * position - proxy.size.width * 0.22, y: -proxy.size.height * 0.3)
        }
    }
}

/// Specks of light drifting upward, like dust in late sun.
struct Motes: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for index in 0 ..< 26 {
                    let seed = Double(index) * 12.9898
                    let speed = 0.035 + (sin(seed) + 1) * 0.02
                    let x = CGFloat((sin(seed * 1.7) + 1) / 2) * size.width + CGFloat(sin(t * 0.6 + seed) * 8)
                    let rise = CGFloat((t * speed + (cos(seed) + 1) / 2).truncatingRemainder(dividingBy: 1))
                    let y = size.height - rise * size.height
                    let radius = CGFloat(1 + (sin(seed * 3.1) + 1))
                    let alpha = 0.25 + 0.35 * (sin(t * 1.3 + seed) + 1) / 2
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius, height: radius)),
                                 with: .color(.white.opacity(alpha)))
                }
            }
        }
    }
}
