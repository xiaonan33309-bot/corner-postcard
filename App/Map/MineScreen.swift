import SwiftUI
import UIKit

/// 我的: the traveller card, counts, the postcards this person put on the map (withdraw one or all), the ones they
/// kept, and a second page with the rules, help, blocked travellers and the other things seldom needed.
struct MineScreen: View {
    let close: () -> Void
    @EnvironmentObject private var store: PostcardStore
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var travellers: TravellerStore
    @EnvironmentObject private var images: MapImages
    @State private var confirmingWithdrawAll = false
    @State private var confirmingDeleteCard = false
    @State private var deletingCard = false
    @State private var showingRules = false
    @State private var opened: MapHomeScreen.PopupRequest?
    @EnvironmentObject private var model: AppModel
    @State private var cardPicture: UIImage?
    @State private var showingLicenses = false
    @State private var showingModels = false
    /// The second page: the rules, help, models, and leaving the map.
    @State private var inSettings = false
    @State private var updating: PostcardDraft?
    @State private var withdrawing: SharedMapModel.PublishedEntry?
    @State private var shared: SharedFile?
    @State private var toast: LocalizedStringKey?
    @EnvironmentObject private var updater: ModelUpdater
    @Environment(\.openURL) private var openURL

    var body: some View {
        pages
        .confirmationDialog(Text("从街角地图撤回这张？"), isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
                            titleVisibility: .visible, presenting: withdrawing) { entry in
            Button("撤回", role: .destructive) {
                Task {
                    do {
                        try await map.withdraw(entry)
                        flash("已从街角地图撤回")
                    } catch { model.error = SharedMapError.text(for: error) }
                }
            }
            .accessibilityIdentifier("withdraw-confirm")
        } message: { _ in
            Text("别人不再看得到，本机打卡册里的会留下。")
        }
        .confirmationDialog(Text("从街角地图撤回全部 \(map.published.count) 张？"), isPresented: $confirmingWithdrawAll,
                            titleVisibility: .visible) {
            Button("全部撤回", role: .destructive) {
                Task {
                    do { try await map.withdrawAll() } catch { model.error = SharedMapError.text(for: error) }
                }
            }
        }
        .confirmationDialog(Text("删除旅人证？"), isPresented: $confirmingDeleteCard, titleVisibility: .visible) {
            Button("删除旅人证", role: .destructive) { deleteCard() }
        } message: {
            Text("昵称、编号和街角地图上的明信片都会删除，不能恢复。本机打卡册里的明信片会留下。")
        }
        .overlay { if deletingCard { ProgressView().controlSize(.large).tint(Quiet.dusk) } }
        .allowsHitTesting(!deletingCard)
        .modifier(ErrorAlert())
        .sheet(isPresented: $showingModels) {
            ModelsSheet().environmentObject(updater).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingRules) { RulesSheet().presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showingLicenses) { LicensesSheet().presentationDetents([.large]) }
    }

    private var pages: some View {
        ZStack {
            if inSettings {
                settingsPage.transition(.move(edge: .trailing))
            } else {
                minePage.transition(.move(edge: .leading))
            }
        }
        .background(Quiet.mist.ignoresSafeArea())
        .task(id: store.latest?.id) { await loadCardPicture() }
        // 导航 on a kept postcard: the way is drawn on the map under this page.
        .onChange(of: map.navigateTo) { _, target in if target != nil { close() } }
        .modifier(SwipeBack(active: inSettings) { show(settings: false) })
        .overlay {
            if let updating {
                PublishPrompt(draft: updating, layout: updating.card.layout) { outcome in
                    withAnimation(Motion.settle) { self.updating = nil }
                    if outcome == .published { flash("已放到街角地图") }
                }
                .transition(.fade)
            }
        }
        // Not swiped away in the middle of an upload.
        .interactiveDismissDisabled(updating != nil)
        .overlay(alignment: .bottom) {
            if let toast { QuietToast(text: toast).padding(.bottom, 40).transition(.fade) }
        }
        .sheet(item: $shared) { file in
            ShareSheet(items: [file.url]) { _ in shared = nil }.presentationDetents([.medium, .large])
        }
        .overlay {
            if let opened {
                MapPostcardPopup(request: opened) { withAnimation(Motion.settle) { self.opened = nil } }
                    .transition(.opacity)
            }
        }
    }

    private static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }()

    /// Everything about the traveller goes, on the map and here; the postcards in the album stay.
    private func deleteCard() {
        guard let traveller = travellers.traveller else { return }
        deletingCard = true
        Task {
            defer { deletingCard = false }
            do {
                try await map.forget(traveller)
                close()
                travellers.remove()
            } catch {
                model.error = SharedMapError.text(for: error)
            }
        }
    }

    private var minePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("我的").font(Quiet.title(28)).foregroundStyle(Quiet.ink).padding(.top, 6)
                ownCard.padding(.top, 18)
                stats.padding(.top, 16)
                section("我放上去的", eyebrow: "On the map") { publishedList }
                section("我收藏的", eyebrow: "Kept") { keptGrid }
                row("gearshape", "设置与帮助") { show(settings: true) }
                    .quietCard(radius: 18)
                    .accessibilityIdentifier("settings")
                    .padding(.top, 26)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        // Stays put while the page scrolls, so the way back to the map is always in sight.
        .safeAreaInset(edge: .top, spacing: 0) {
            header {
                WayOut.back("地图", action: close).accessibilityIdentifier("mine-close")
                Spacer(minLength: 8)
                Image("Logo").resizable().scaledToFit()
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Quiet.ink.opacity(0.14), radius: 6, y: 3)
                    .accessibilityHidden(true)
            }
        }
    }

    private var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("设置与帮助").font(Quiet.title(28)).foregroundStyle(Quiet.ink).lineLimit(1).minimumScaleFactor(0.7).padding(.top, 6)
                VStack(spacing: 0) {
                    row("square.and.arrow.up", "分享旅人证") { Task { await shareCard() } }
                        .accessibilityIdentifier("share-card")
                    Divider().padding(.leading, 58)
                    row("sparkles", "AI 模型", detail: updater.progressText) { showingModels = true }
                        .accessibilityIdentifier("models")
                }
                .quietCard(radius: 18)
                .padding(.top, 18)
                VStack(spacing: 0) {
                    row("questionmark.circle", "使用帮助") { openURL(SupportSite.help) }
                        .accessibilityIdentifier("help")
                    Divider().padding(.leading, 58)
                    row("envelope", "联系我们") {
                        openURL(SupportSite.mail) { opened in
                            guard !opened else { return }
                            // No mail app on this iPhone.
                            UIPasteboard.general.string = SupportSite.address
                            model.error = String(localized: "没有邮件 App，地址已复制：\(SupportSite.address)")
                        }
                    }
                        .accessibilityIdentifier("contact")
                    Divider().padding(.leading, 58)
                    row("doc.text", "街角公约") { showingRules = true }
                        .accessibilityIdentifier("rules")
                    Divider().padding(.leading, 58)
                    row("hand.raised", "隐私政策") { openURL(SupportSite.privacy) }
                        .accessibilityIdentifier("privacy")
                    Divider().padding(.leading, 58)
                    row("doc.plaintext", "开源与许可") { showingLicenses = true }
                        .accessibilityIdentifier("licenses")
                }
                .quietCard(radius: 18)
                .padding(.top, 16)
                if !map.blocked.isEmpty { section("屏蔽的人", eyebrow: "Blocked") { blockedList } }
                VStack(spacing: 0) {
                    if !map.published.isEmpty {
                        row("arrow.uturn.backward.circle", "全部撤回", tint: Quiet.postmark) { confirmingWithdrawAll = true }
                            .accessibilityIdentifier("withdraw-all")
                        Divider().padding(.leading, 58)
                    }
                    row("person.crop.circle.badge.minus", "删除旅人证", tint: Quiet.postmark) { confirmingDeleteCard = true }
                        .disabled(deletingCard)
                        .accessibilityIdentifier("delete-card")
                }
                .quietCard(radius: 18)
                .padding(.top, 16)
                Text(verbatim: "\(Self.version) · Powered by Stability AI")
                    .font(Quiet.body(12)).foregroundStyle(Quiet.secondary)
                    .padding(.leading, 14).padding(.top, 14)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            header {
                WayOut.back("我的") { show(settings: false) }.accessibilityIdentifier("settings-close")
                Spacer(minLength: 8)
            }
        }
    }

    private func show(settings: Bool) {
        withAnimation(Motion.settle) { inSettings = settings }
    }

    private func header<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(content: content)
            .padding(.horizontal, 20)
            .padding(.top, 20).padding(.bottom, 10)
            .background(Quiet.mist.opacity(0.96))
    }

    private func shareCard() async {
        guard let traveller = travellers.traveller else { return }
        let card = TravellerCard(nickname: traveller.nickname, number: traveller.number, issued: traveller.issued,
                                 picture: cardPicture, animated: false)
            .frame(width: 360)
            .padding(24)
            .background(Quiet.mist)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let image = renderer.uiImage else { return }
        do { shared = SharedFile(url: try await PostcardExporter.shareFile(image, serial: 0)) } catch { model.report(error) }
    }

    private func flash(_ text: LocalizedStringKey) {
        withAnimation(Motion.settle) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(Motion.settle) { toast = nil }
        }
    }

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// The traveller card itself, its picture the latest postcard (a sample until the first one).
    @ViewBuilder private var ownCard: some View {
        if let traveller = travellers.traveller {
            TravellerCard(nickname: traveller.nickname, number: traveller.number, issued: traveller.issued,
                          picture: cardPicture, pictureHeight: 190)
        }
    }

    private func loadCardPicture() async {
        if let latest = store.latest, let image = await store.thumbnail(for: latest, longEdge: 900) {
            cardPicture = image
        } else if cardPicture == nil, let sample = SamplePostcard.all.first {
            cardPicture = await Task.detached(priority: .userInitiated) { sample.art }.value
        }
    }

    private var stats: some View {
        HStack(spacing: 0) {
            stat(map.published.filter { $0.shared.removed != true }.count, "公开中")
            Divider().frame(height: 34)
            stat(store.cards.count, "张在本机")
            Divider().frame(height: 34)
            stat(AlbumIndex.placeCount(store.cards), "处街角")
        }
        .padding(.vertical, 16)
        .quietCard(radius: 20)
        .accessibilityIdentifier("mine-stats")
    }

    private func stat(_ value: Int, _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: "\(value)").font(Quiet.number(30)).foregroundStyle(Quiet.ink)
            Text(label).font(Quiet.body(11.5)).foregroundStyle(Quiet.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func section<Content: View>(_ title: LocalizedStringKey, eyebrow: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(Quiet.body(16, weight: .medium)).foregroundStyle(Quiet.ink).lineLimit(1)
                Eyebrow(text: eyebrow)
            }
            content()
        }
        .padding(.top, 26)
    }

    @ViewBuilder private var publishedList: some View {
        if map.published.isEmpty {
            HStack(spacing: 12) {
                QuietGlyph(systemImage: "map", size: 15, plate: 34, tint: Quiet.faint)
                Text("还没有放上去的明信片").font(Quiet.body(14)).foregroundStyle(Quiet.secondary).lineLimit(1)
                Spacer()
            }
            .padding(16)
            .quietCard(radius: 18)
        } else {
            VStack(spacing: 0) {
                ForEach(map.published) { entry in
                    publishedRow(entry)
                    if entry != map.published.last { Divider().padding(.horizontal, 12) }
                }
            }
            .quietCard(radius: 18)
        }
    }

    /// One quiet line for each postcard: the picture opens it, and what can be done with it stands beside it.
    private func publishedRow(_ entry: SharedMapModel.PublishedEntry) -> some View {
        let card = store.cards.first { $0.id == entry.cardID }
        let removed = entry.shared.removed == true
        return HStack(spacing: 4) {
            Button {
                opened = MapHomeScreen.PopupRequest(postcards: [entry.shared], start: entry.shared.id, mine: true)
            } label: {
                HStack(spacing: 12) {
                    PinThumbnail(image: images.image(for: entry.shared, size: .pin) ?? card.flatMap { images.image(for: $0, store: store) })
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: entry.shared.place.isEmpty ? String(localized: "街角") : entry.shared.place)
                            .font(Typeface.kai(15.5)).foregroundStyle(Quiet.ink).lineLimit(1).minimumScaleFactor(0.7)
                        if removed {
                            Text("被举报，已撤下").font(Quiet.body(11.5)).foregroundStyle(Quiet.postmark).lineLimit(1).minimumScaleFactor(0.7)
                        } else {
                            Text(verbatim: PostcardFormat.dotted(entry.shared.taken)).font(Quiet.body(11.5).monospacedDigit())
                                .foregroundStyle(Quiet.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityIdentifier("published-open")
            // The card was changed after it went up.
            if let card, card.location != nil, !removed, map.isOutdated(card) {
                rowAction("更新", systemImage: "arrow.triangle.2.circlepath", identifier: "published-update") {
                    Task {
                        let draft = await model.draft(for: card)
                        withAnimation(Motion.settle) { updating = draft }
                    }
                }
            }
            rowAction("分享", systemImage: "square.and.arrow.up", identifier: "published-share") { Task { await share(entry.shared) } }
            rowAction("撤回", systemImage: "arrow.uturn.backward", identifier: "published-withdraw") { withdrawing = entry }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 12)
    }

    private func rowAction(_ title: LocalizedStringKey, systemImage: String, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 16, weight: .light)).frame(height: 20)
                Text(title).font(Quiet.body(11)).lineLimit(1).minimumScaleFactor(0.65)
            }
            .foregroundStyle(Quiet.ink.opacity(0.8))
            .frame(width: 54)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier(identifier)
    }

    private func share(_ postcard: SharedPostcard) async {
        // Read from this phone, or fetched again from the map: a moment either way.
        for _ in 0 ..< 50 {
            if let image = images.image(for: postcard) {
                do { shared = SharedFile(url: try await PostcardExporter.shareFile(image, serial: 0)) } catch { model.report(error) }
                return
            }
            if images.isMissing(postcard, size: .full) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        flash("画面还没下载好，稍等一下")
    }

    @ViewBuilder private var keptGrid: some View {
        if map.kept.isEmpty {
            HStack(spacing: 12) {
                QuietGlyph(systemImage: "bookmark", size: 15, plate: 34, tint: Quiet.faint)
                Text("在地图上点书签收藏").font(Quiet.body(14)).foregroundStyle(Quiet.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
            }
            .padding(16)
            .quietCard(radius: 18)
        } else {
            keptRow
        }
    }

    private var keptRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(map.kept) { postcard in
                    Button {
                        opened = MapHomeScreen.PopupRequest(postcards: map.kept, start: postcard.id)
                    } label: {
                        SharedPostcardPicture(postcard: postcard, size: .card)
                            .frame(height: 104)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .shadow(color: Quiet.ink.opacity(0.12), radius: 8, y: 4)
                    }
                    .buttonStyle(PressableStyle(scale: 0.97))
                    .accessibilityIdentifier("kept-card")
                }
            }
        }
        .frame(height: 120)
    }

    private var blockedList: some View {
        VStack(spacing: 0) {
            ForEach(map.blocked) { traveller in
                HStack(spacing: 12) {
                    InitialStamp(nickname: traveller.nickname, size: 32)
                    Text(verbatim: traveller.nickname).font(Typeface.kai(15)).foregroundStyle(Quiet.ink).lineLimit(1)
                    Text(verbatim: TravellerNumber.formatted(traveller.code)).font(Quiet.mono(10.5))
                        .foregroundStyle(Quiet.secondary).lineLimit(1)
                    Spacer()
                    Button("解除") { map.unblock(traveller) }
                        .font(Quiet.body(13))
                        .foregroundStyle(Quiet.dusk)
                }
                .padding(.horizontal, 14).frame(minHeight: 52)
                if traveller != map.blocked.last { Divider().padding(.leading, 58) }
            }
        }
        .quietCard(radius: 18)
    }

    private func row(_ systemImage: String, _ title: LocalizedStringKey, detail: String? = nil, tint: Color = Quiet.ink,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                QuietGlyph(systemImage: systemImage, size: 14, plate: 30, tint: tint == Quiet.ink ? Quiet.dusk : tint)
                Text(title).font(Quiet.body(15)).foregroundStyle(tint).lineLimit(1)
                Spacer()
                if let detail {
                    Text(verbatim: detail).font(Quiet.body(13).monospacedDigit()).foregroundStyle(Quiet.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .light)).foregroundStyle(Quiet.faint)
            }
            .padding(.horizontal, 14).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The app's pages on the web, in the language the app is shown in.
enum SupportSite {
    static func page(_ path: String, language: String) -> URL {
        let folder: String
        switch language {
        case "zh-Hans", "zh-Hant", "ja", "ko", "fr", "de", "es", "es-419", "it", "pt-BR", "pt-PT": folder = language.lowercased() + "/"
        default: folder = ""
        }
        return URL(string: "https://xiaonan33309-bot.github.io/streetroam-support/" + folder + path)!
    }

    private static var language: String { Bundle.main.preferredLocalizations.first ?? "en" }
    static var help: URL { page("support/", language: language) }
    static var privacy: URL { page("privacy/", language: language) }
    static let address = "info@mbtix-g.com"
    static let mail = URL(string: "mailto:" + address)!
}

/// The AI models this iPhone has downloaded: how much room they take, taking one off again, and looking for new
/// ones. What the app came with is always there and is what it goes back to.
struct ModelsSheet: View {
    @EnvironmentObject private var updater: ModelUpdater
    @Environment(\.dismiss) private var dismiss
    @State private var packs: [ModelLibrary.Downloaded] = []
    @State private var removing: ModelLibrary.Downloaded?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WayOut { dismiss() }.accessibilityIdentifier("models-close")
                Text("AI 模型").font(Quiet.title(24)).foregroundStyle(Quiet.ink).lineLimit(1)
                if updater.state != .idle {
                    ModelUpdateCard(updater: updater)
                } else {
                    DuskButton(title: updater.lookedUp ? "已经是最新的" : "看看有没有新的", systemImage: "arrow.down.circle",
                               enabled: !updater.checking && !updater.lookedUp) { updater.check(force: true) }
                        .accessibilityIdentifier("models-check")
                }
                VStack(spacing: 0) {
                    if packs.isEmpty {
                        Text("没有另外下载的模型，用的是 App 自带的。")
                            .font(Quiet.body(14)).foregroundStyle(Quiet.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    ForEach(packs) { pack in
                        HStack(spacing: 12) {
                            QuietGlyph(systemImage: "sparkles", size: 14, plate: 32)
                            Text(ModelUpdateCard.title(pack.id)).font(Quiet.body(15)).foregroundStyle(Quiet.ink).lineLimit(1)
                            Spacer()
                            Text(verbatim: ModelUpdateCard.megabytes(pack.size)).font(Quiet.mono(12)).foregroundStyle(Quiet.secondary)
                            Button { removing = pack } label: {
                                Image(systemName: "trash").font(.system(size: 15, weight: .light)).foregroundStyle(Quiet.postmark)
                                    .frame(width: 40, height: 44)
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel(Text("删除"))
                        }
                        .padding(.leading, 14).padding(.trailing, 6)
                        if pack != packs.last { Divider().padding(.leading, 58) }
                    }
                }
                .quietCard(radius: 18)
            }
            .padding(20)
        }
        .background(Quiet.mist.ignoresSafeArea())
        .task(id: updater.state) { packs = await updater.library.downloaded() }
        .confirmationDialog(Text("删除后改用 App 自带的模型，需要时可以再下载。"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { pack in
            Button("删除", role: .destructive) {
                Task {
                    updater.remove(pack.id)
                    packs = await updater.library.downloaded()
                }
            }
        }
    }
}

/// Third-party model licences the app must hand to its users. The one-step drawer is built on SD-Turbo,
/// so the Stability AI Community License asks for its full text, a Notice file and "Powered by Stability AI".
struct LicensesSheet: View {
    @Environment(\.dismiss) private var dismiss

    static let files: [(title: String, resource: String)] = [
        ("AnimeTurbo · Notice", "AnimeTurbo-NOTICE"),
        ("Stability AI Community License", "StabilityAI-LICENSE"),
        ("Real-ESRGAN (BSD 3-Clause)", "RealESRGAN-LICENSE"),
        ("PictureCheck (Apache 2.0)", "PictureCheck-LICENSE"),
    ]

    var body: some View {
        NavigationStack {
            List(Self.files, id: \.resource) { file in
                NavigationLink(file.title) {
                    ScrollView {
                        Text(verbatim: Self.text(file.resource))
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                    }
                    .navigationTitle(Text(verbatim: file.title))
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .navigationTitle(Text("开源与许可"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("licenses-close")
                }
            }
        }
    }

    static func text(_ resource: String) -> String {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }
}
