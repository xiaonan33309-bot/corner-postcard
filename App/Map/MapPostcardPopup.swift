import SwiftUI
import UIKit

/// A postcard opened on the map: a popup over the dimmed, blurred map. The uploader's postcard is shown as they made
/// it, in their front's own proportions; a slim white bar under it names who sent it, with 收藏 and 分享, and 导航 leads there.
/// Swipe for the other postcards of this corner. 举报 reports or blocks.
struct MapPostcardPopup: View {
    let request: MapHomeScreen.PopupRequest
    /// Taking the person's own postcard off the map, or putting its changed version up. Only from 我的.
    struct OwnActions {
        let isOutdated: (SharedPostcard) -> Bool
        let update: (SharedPostcard) -> Void
        let withdraw: (SharedPostcard) -> Void
    }
    var own: OwnActions?
    let close: () -> Void
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var images: MapImages
    @State private var current: String = ""
    @State private var reporting: SharedPostcard?
    @State private var shareURL: URL?
    @State private var enlarged: Enlarged?
    @State private var toast: LocalizedStringKey?

    /// Reported or blocked ones, and own ones taken off the map, leave the popup at once. Nothing else does:
    /// a postcard whose bookmark is taken off stays until the popup closes.
    private var postcards: [SharedPostcard] {
        if request.mine {
            let up = Set(map.published.map(\.id))
            return request.postcards.filter { up.contains($0.id) }
        }
        let blocked = Set(map.blocked.map(\.code))
        return request.postcards.filter { !blocked.contains($0.code) && !map.reported.contains($0.id) }
    }

    /// The person's own postcard, found on the map after a reinstall: nothing to report.
    private func isOwn(_ postcard: SharedPostcard) -> Bool {
        request.mine || map.published.contains { $0.id == postcard.id }
    }

    private var index: Int { postcards.firstIndex { $0.id == current } ?? 0 }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.086, blue: 0.133).opacity(0.58)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            VStack(spacing: 14) {
                header
                pages
                dots
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 21, weight: .light))
                        .foregroundStyle(Quiet.ink)
                        .frame(width: 62, height: 62)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(Text("关闭"))
                .accessibilityIdentifier("popup-close")
                .padding(.top, 6)
            }
            .padding(.vertical, 20)
            if let toast {
                VStack { Spacer(); QuietToast(text: toast).padding(.bottom, 110) }
                    .transition(.fade)
            }
        }
        .onAppear { current = request.start }
        .onChange(of: postcards.map(\.id)) { old, live in
            // While the report sheet is up, its answer closes the popup, after the thank-you has been seen.
            if live.isEmpty {
                if reporting == nil { close() }
            } else if !live.contains(current) {
                // The next one takes its place.
                current = live[min(old.firstIndex(of: current) ?? 0, live.count - 1)]
            }
        }
        .sheet(item: $reporting) { postcard in
            ReportSheet(postcard: postcard) { done in
                reporting = nil
                switch done {
                case .cancelled: return
                case .sent: flash("已隐藏，谢谢你告诉我们")
                case .waiting: flash("已隐藏，连上 iCloud 后会送出举报")
                }
                guard postcards.isEmpty else { return }
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    close()
                }
            }
            .environmentObject(map)
            .presentationDetents([.height(660), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: Binding(get: { shareURL.map(ShareFile.init) }, set: { if $0 == nil { shareURL = nil } })) { file in
            ShareSheet(items: [file.url]) { _ in shareURL = nil }
                .presentationDetents([.medium, .large])
        }
    }

    private var header: some View {
        HStack {
            if postcards.indices.contains(index) {
                let postcard = postcards[index]
                HStack(spacing: 8) {
                    Image(systemName: "mappin").font(.system(size: 12))
                    Text(verbatim: postcard.place.isEmpty ? String(localized: "街角") : postcard.place)
                        .font(Typeface.kai(16))
                        .lineLimit(1).minimumScaleFactor(0.75)
                    if postcards.count > 1 {
                        Text(verbatim: "\(index + 1)/\(postcards.count)")
                            .font(Quiet.mono(12))
                            .opacity(0.75)
                            .accessibilityIdentifier("popup-position")
                    }
                    if postcard.sampleName != nil {
                        Text("样例").font(Quiet.body(10.5, weight: .medium))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.white.opacity(0.22), in: Capsule())
                    }
                }
                .foregroundStyle(.white)
                Spacer()
                if !isOwn(postcard) {
                    Button { reporting = postcard } label: {
                        Label("举报", systemImage: "flag")
                            .font(Quiet.body(13.5))
                            .foregroundStyle(.white)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 13)
                            .frame(minHeight: 38)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("举报或屏蔽"))
                    .accessibilityIdentifier("popup-more")
                }
            }
        }
        .padding(.horizontal, 22)
    }

    private var pages: some View {
        TabView(selection: $current) {
            ForEach(postcards) { postcard in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SharedPostcardPicture(postcard: postcard)
                        .frame(maxWidth: 358)
                        .contentShape(Rectangle())
                        .onTapGesture { enlarged = images.image(for: postcard).map { Enlarged(id: postcard.id, image: $0) } }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint(Text("轻点放大查看"))
                        .accessibilityIdentifier("popup-picture")
                        .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                    authorBar(postcard)
                        .frame(maxWidth: 358)
                        .padding(.top, 12)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .tag(postcard.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        // Pulled down, the postcard is put away.
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            guard drag.translation.height > 110, abs(drag.translation.width) < drag.translation.height / 2 else { return }
            close()
        })
        .fullScreenCover(item: $enlarged) { picture in
            PictureViewer(image: picture.image) { enlarged = nil }
        }
        .accessibilityIdentifier("popup-pages")
    }

    private func authorBar(_ postcard: SharedPostcard) -> some View {
        VStack(spacing: 12) {
            authorRow(postcard)
            // The person knows the way to their own corners.
            if !isOwn(postcard) {
                DuskButton(title: "导航", systemImage: "arrow.triangle.turn.up.right.diamond") {
                    map.navigateTo = postcard
                    close()
                }
                .accessibilityIdentifier("popup-navigate")
            }
            if let own {
                HStack(spacing: 10) {
                    GhostButton(title: "撤回", systemImage: "arrow.uturn.backward", tall: true) { own.withdraw(postcard) }
                        .accessibilityIdentifier("published-withdraw")
                    if own.isOutdated(postcard) {
                        DuskButton(title: "更新地图", systemImage: "arrow.triangle.2.circlepath") { own.update(postcard) }
                            .accessibilityIdentifier("published-update")
                    }
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 14)
        .background(.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .sensoryFeedback(.selection, trigger: map.isKept(postcard))
    }

    private func authorRow(_ postcard: SharedPostcard) -> some View {
        HStack(spacing: 10) {
            InitialStamp(nickname: postcard.nickname, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: postcard.nickname)
                    .font(Typeface.kai(18))
                    .foregroundStyle(Quiet.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(verbatim: PostcardFormat.dotted(postcard.taken))
                    .font(Quiet.mono(10.5))
                    .foregroundStyle(Quiet.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            barIcon(map.isKept(postcard) ? "bookmark.fill" : "bookmark", label: "收藏", identifier: "popup-keep") {
                map.toggleKeep(postcard)
                flash(map.isKept(postcard) ? "已收藏" : "已取消收藏")
            }
            barIcon("square.and.arrow.up", label: "分享", identifier: "popup-share") { share(postcard) }
        }
    }

    private func barIcon(_ systemImage: String, label: LocalizedStringKey, identifier: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            QuietGlyph(systemImage: systemImage, size: 17, plate: 40)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    private var dots: some View {
        HStack(spacing: 6) {
            // More than fit in a row of dots: the number beside the place says where one is.
            if (2 ... 9).contains(postcards.count) {
                ForEach(postcards) { postcard in
                    Capsule().fill(.white.opacity(postcard.id == current ? 1 : 0.4))
                        .frame(width: postcard.id == current ? 16 : 6, height: 6)
                }
            }
        }
        .frame(height: 6)
        .animation(Motion.settle, value: current)
        .accessibilityHidden(true)
    }

    private func share(_ postcard: SharedPostcard) {
        guard let image = images.image(for: postcard) else { return flash("画面还没下载好，稍等一下") }
        Task { shareURL = try? await PostcardExporter.shareFile(image, serial: 0) }
    }

    private func flash(_ text: LocalizedStringKey) {
        withAnimation(Motion.settle) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Motion.settle) { toast = nil }
        }
    }

    private struct Enlarged: Identifiable {
        let id: String
        let image: UIImage
    }

    private struct ShareFile: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }
}

/// 举报与屏蔽: why it should go, and blocking the traveller. The postcard disappears for this person at once.
struct ReportSheet: View {
    let postcard: SharedPostcard
    enum Outcome { case sent, waiting, cancelled }
    let done: (Outcome) -> Void
    @State private var sending = false
    @EnvironmentObject private var map: SharedMapModel
    @State private var reason: ReportRules.Reason?
    @State private var alsoBlock = false

    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Quiet.mist.ignoresSafeArea())
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            WayOut { done(.cancelled) }.padding(.bottom, 18).accessibilityIdentifier("report-close")
            HStack(spacing: 12) {
                InitialStamp(nickname: postcard.nickname, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: postcard.nickname).font(Typeface.kai(17)).foregroundStyle(Quiet.ink)
                    Text(verbatim: postcard.place.isEmpty ? postcard.number : postcard.place + " · " + postcard.number)
                        .font(Quiet.body(12)).foregroundStyle(Quiet.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.bottom, 18)

            Text("举报原因").font(Quiet.body(13)).foregroundStyle(Quiet.secondary).lineLimit(1).padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(ReportRules.Reason.allCases, id: \.self) { item in
                    Button {
                        reason = item
                    } label: {
                        HStack {
                            Text(title(item)).font(Quiet.body(15)).foregroundStyle(Quiet.ink).lineLimit(1)
                            Spacer()
                            Image(systemName: reason == item ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(reason == item ? Quiet.dusk : Quiet.faint)
                        }
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reason == item ? .isSelected : [])
                    .accessibilityIdentifier("report-" + item.rawValue)
                    if item != ReportRules.Reason.allCases.last { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .quietCard(radius: 16)

            Toggle(isOn: $alsoBlock) {
                Text("同时屏蔽 \(postcard.nickname)").font(Quiet.body(15)).foregroundStyle(Quiet.ink).lineLimit(1)
            }
            .tint(Quiet.dusk)
            .padding(.horizontal, 16).frame(minHeight: 52)
            .quietCard(radius: 16)
            .padding(.top, 12)
            .accessibilityIdentifier("report-block")

            HStack(spacing: 10) {
                GhostButton(title: "只屏蔽") {
                    map.block(postcard)
                    done(.sent)
                }
                .accessibilityIdentifier("block-only")
                DuskButton(title: "举报", enabled: reason != nil && !sending) {
                    guard let reason else { return }
                    sending = true
                    if alsoBlock { map.block(postcard) }
                    Task { done(await map.report(postcard, reason: reason) ? .sent : .waiting) }
                }
                .accessibilityIdentifier("report-send")
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 12)
    }

    private func title(_ reason: ReportRules.Reason) -> LocalizedStringKey {
        switch reason {
        case .unpleasant: return "让人不舒服"
        case .personal: return "拍到了别人的隐私"
        case .spam: return "广告或骚扰"
        case .wrongPlace: return "地点不对"
        case .other: return "其他"
        }
    }
}
