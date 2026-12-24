import SwiftUI

/// The prompt that rises over the album when newer AI models are available, and shows the download after
/// the person taps 更新. A navy card, readable over the light map, with plain labelled buttons, like the rest of the app.
struct ModelUpdateCard: View {
    @ObservedObject var updater: ModelUpdater
    @State private var askingForCellular = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch updater.state {
            case .offering(let updates):
                offer(updates)
            case .downloading(let received, let total):
                switch updater.waiting {
                case .network: header(Text("等待网络，连上后接着下载"), systemImage: "wifi.slash")
                case .wifi: header(Text("等待 Wi-Fi，连上后接着下载"), systemImage: "wifi")
                case nil: header(Text("正在更新模型"), systemImage: "arrow.down.circle")
                }
                ProgressView(value: Double(received), total: Double(max(total, 1)))
                    .tint(.white)
                    .animation(.linear(duration: 0.2), value: received)
                HStack {
                    Text(verbatim: "\(Self.megabytes(received)) / \(Self.megabytes(total))")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                    Button("暂停") { updater.pause() }
                        .buttonStyle(CardButtonStyle(filled: false))
                        .accessibilityIdentifier("model-update-pause")
                }
            case .installing(let step, let count):
                header(Text("正在安装新模型…"), systemImage: "gearshape.2")
                ProgressView(value: Double(step), total: Double(max(count, 1)))
                    .tint(.white)
                    .animation(.linear(duration: 0.3), value: step)
                    .accessibilityIdentifier("model-install-progress")
                HStack {
                    Text("第 \(step + 1) 步，共 \(count) 步")
                        .font(.system(size: 13).monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                    Spacer()
                    // Core ML reports nothing within a step: this shows that it is still working.
                    ProgressView().tint(.white)
                }
                Text("可以照常使用 App。离开 App 后会暂停，回来接着装。")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            case .finished:
                header(Text("模型已更新，下一张照片起使用"), systemImage: "checkmark.circle")
            case .failed(let message):
                header(Text(verbatim: message), systemImage: "exclamationmark.circle")
                // For testers; everyone else sees only the sentence above.
                if ModelUpdatePlanner.isTestFlight, let detail = updater.failureDetail {
                    Text(verbatim: detail)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                if updater.canRetry, updater.keepsFiles {
                    Text("已下载的文件会保留，重试时不用重新下载。")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button("好") { updater.dismiss() }
                        .buttonStyle(CardButtonStyle(filled: !updater.canRetry))
                    if updater.canRetry {
                        Button("重试") { updater.retry() }
                            .buttonStyle(CardButtonStyle(filled: true))
                    }
                }
            case .idle:
                EmptyView()
            }
        }
        .padding(18)
        .frame(maxWidth: 440)
        .background(Palette.navy, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 0.6))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model-update-card")
    }

    @ViewBuilder
    private func offer(_ updates: [ModelUpdate]) -> some View {
        header(Text("有新的 AI 模型"), systemImage: "sparkles")
        VStack(alignment: .leading, spacing: 8) {
            ForEach(updates) { update in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(update.pack.id))
                        .font(Typeface.kaiScaled(15, relativeTo: .callout))
                        .foregroundStyle(.white)
                    if let notes = ModelUpdatePlanner.notes(update.pack, language: Self.language) {
                        Text(verbatim: notes)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        let saved = updater.savedSize
        let isComplete = saved > 0 && saved >= updater.totalSize
        (isComplete ? Text("已经下载好了，只需要安装。")
            : saved > 0
            ? Text("已下载 \(Self.megabytes(saved))，共 \(Self.megabytes(updater.totalSize))，会接着下载剩下的。")
            : Text("共 \(Self.megabytes(updater.totalSize))。更新在后台进行，可以照常使用，进度在「设置与帮助」里看。"))
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.78))
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
            Spacer()
            Button("稍后") { withAnimation(Motion.settle) { updater.postpone() } }
                .buttonStyle(CardButtonStyle(filled: false))
                .accessibilityIdentifier("model-update-later")
            Button(isComplete ? "安装" : saved > 0 ? "继续下载" : "更新") {
                if updater.isExpensive, !isComplete { askingForCellular = true } else { start(cellular: false) }
            }
                .buttonStyle(CardButtonStyle(filled: true))
                .accessibilityIdentifier("model-update-now")
        }
        .confirmationDialog(Text("现在用的是移动数据"), isPresented: $askingForCellular, titleVisibility: .visible) {
            Button("用移动数据下载 \(Self.megabytes(updater.totalSize - saved))") { start(cellular: true) }
            Button("连上 Wi-Fi 再下载") { start(cellular: false) }
        }
    }

    private func start(cellular: Bool) {
        withAnimation(Motion.settle) { updater.start(cellular: cellular) }
    }

    private func header(_ title: Text, systemImage: String) -> some View {
        Label { title } icon: { Image(systemName: systemImage) }
            .font(Typeface.kaiScaled(17, relativeTo: .headline))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
    }

    static var language: String { Bundle.main.preferredLocalizations.first ?? "zh-Hans" }

    static func title(_ packID: String) -> LocalizedStringKey {
        switch packID {
        case "anime": return "动画画风"
        case "animeturbo", "animeportrait": return "精细画风"
        case "sharpen": return "画面清晰度"
        case "viewadjust": return "AI 构图"
        case "message": return "自动留言"
        default: return LocalizedStringKey(packID)
        }
    }

    static func megabytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// How far a model update is, small on the map from 更新 until the model is in use; a tap opens 我的's page about it.
struct ModelProgressChip: View {
    @EnvironmentObject private var updater: ModelUpdater
    let open: () -> Void

    var body: some View {
        if updater.isUnderWay {
            Button(action: open) {
                HStack(spacing: 7) {
                    ZStack {
                        Circle().stroke(Quiet.dusk.opacity(0.2), lineWidth: 2.2)
                        Circle().trim(from: 0, to: updater.fraction)
                            .stroke(Quiet.dusk, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 13, height: 13)
                    Text("AI 模型").foregroundStyle(Quiet.ink.opacity(0.8))
                    if let progress = updater.progressText {
                        Text(verbatim: progress).monospacedDigit().foregroundStyle(Quiet.dusk)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(Quiet.secondary)
                }
                .font(Quiet.body(12, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(Quiet.card.opacity(0.94), in: Capsule())
                .shadow(color: Quiet.ink.opacity(0.08), radius: 8, y: 3)
                // As easy to hit as a full-size button, though it looks small.
                .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityIdentifier("model-progress")
            .transition(.opacity)
        }
    }
}

/// A small labelled button for the update card: solid white for the main choice, outlined for the other.
private struct CardButtonStyle: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typeface.kaiScaled(15, relativeTo: .callout))
            .foregroundStyle(filled ? Palette.navy : .white)
            .padding(.horizontal, 20)
            .frame(minHeight: 40)
            .background {
                if filled {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.5), lineWidth: 0.8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}
