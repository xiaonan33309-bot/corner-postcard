import SwiftUI
import UIKit

/// One card, full width, on the same page as a freshly drawn one. Opened from the 打卡册 everything that can be done
/// with it is here: share it (its words and place are changed there), save it, put it on the map, delete it, or choose
/// another front. Opened from the map it is only looked at and shared. A swipe goes to the next card.
struct AlbumViewer: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    @EnvironmentObject private var signature: SignatureStore
    @EnvironmentObject private var map: SharedMapModel
    @Environment(\.dismiss) private var dismiss

    let ids: [UUID]
    let start: UUID
    enum Origin { case album, map }
    /// The screen under this one, which the back button names.
    var from: Origin = .album

    @State private var current: UUID?
    @State private var composing: PostcardDraft?
    @State private var zoomed: PostcardDraft?
    @State private var choosingFront = false
    @State private var publishing: PostcardDraft?
    @State private var deleting: [Postcard]?
    @State private var working = false
    @State private var shared: SharedFile?
    @State private var toast: LocalizedStringKey?
    @State private var toastID = 0
    @State private var appeared = false
    @State private var sheen: CGFloat = -0.6

    /// The cards still in the album, in the order they were opened.
    private var cards: [Postcard] {
        let live = Dictionary(uniqueKeysWithValues: store.cards.map { ($0.id, $0) })
        return ids.compactMap { live[$0] }
    }

    private var card: Postcard? {
        cards.first { $0.id == current } ?? cards.first
    }

    var body: some View {
        ZStack {
            PostcardBackdrop(card: card)
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            topBar
                            Spacer(minLength: 14)
                            pager
                            if let card {
                                details(card)
                                    .padding(.top, 30)
                                    .id(card.id)
                                    .transition(.fade)
                            }
                            Spacer(minLength: 20)
                        }
                        .frame(minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                // From the map the card is only looked at and shared.
                if from == .album, let card { actions(card) }
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 30)
        }
        .accessibilityHidden(publishing != nil)
        .overlay(alignment: .bottom) {
            if let pending = model.pendingUndo {
                UndoBar(count: pending.removed.cards.count) { model.undoRemove() }
                    .padding(.bottom, 200)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast {
                QuietToast(text: toast).padding(.bottom, 200).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if let publishing {
                PublishPrompt(draft: publishing, layout: publishing.card.layout) { outcome in
                    withAnimation(Motion.settle) { self.publishing = nil }
                    if outcome == .published { show("已放到街角地图") }
                }
                .transition(.fade)
            }
        }
        .modifier(SwipeBack(active: publishing == nil) { dismiss() })
        .modifier(DeleteGuard(cards: $deleting) { $0.forEach(delete) })
        .modifier(ErrorAlert())
        .environment(\.colorScheme, .light)
        .fullScreenCover(item: $zoomed) { draft in
            ZoomViewer(layout: draft.card.layout, content: model.content(for: draft)) { zoomed = nil }
        }
        .sheet(item: $composing) { draft in
            ComposeSheet(draft: draft, layout: draft.card.layout) { shared in
                composing = nil
                if shared { show("已分享") }
            }
            .environmentObject(model)
            .environmentObject(signature)
        }
        .sheet(item: $shared) { file in
            ShareSheet(items: [file.url]) { completed in
                shared = nil
                if completed { show("已分享") }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $choosingFront) {
            if let card {
                FrontSheet(card: card, current: card.layout, choose: { layout in
                    var changed = card
                    changed.layout = layout
                    withAnimation(Motion.settle) { model.update(changed) }
                }, done: { choosingFront = false }) { EmptyView() }
                    .environmentObject(model)
                    .environmentObject(store)
                    .presentationDetents([.height(312)])
            }
        }
        .onAppear {
            if current == nil { current = start }
            withAnimation(Motion.reveal) { appeared = true }
        }
        .onChange(of: cards.map(\.id)) { _, live in
            if live.isEmpty { dismiss() }
        }
        .sensoryFeedback(.selection, trigger: current)
        .onChange(of: current) { _, _ in playSheen() }
        .task { playSheen() }
    }

    /// A glint crosses the card once it settles, like light on glossy card stock.
    private func playSheen() {
        sheen = -0.6
        withAnimation(.easeInOut(duration: 1.1).delay(0.2)) { sheen = 1.6 }
    }

    private var topBar: some View {
        HStack {
            PagePill(title: from == .album ? "打卡册" : "地图", systemImage: "chevron.left") { dismiss() }
                .accessibilityIdentifier("viewer-close")
            Spacer()
            if let card {
                PagePill(title: "分享", systemImage: "square.and.arrow.up") {
                    Task { if from == .album { await compose(card) } else { await share(card) } }
                }
                .disabled(working)
                .accessibilityIdentifier("viewer-share")
            }
        }
        .overlay {
            if cards.count > 1, let index = cards.firstIndex(where: { $0.id == card?.id }) {
                Text(verbatim: "\(index + 1) / \(cards.count)")
                    .font(Typeface.numerals(14)).tracking(1.5)
                    .foregroundStyle(Quiet.ink.opacity(0.9))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("viewer-position")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    /// A swipe goes to the next card, a tap opens it full screen, and pulling it down closes the page, as in Photos.
    private var pager: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(cards) { item in
                        // Tapping the card opens it full screen to zoom, as on a freshly drawn postcard.
                        ViewerCard(card: item, sheen: item.id == card?.id ? sheen : -0.6) { openZoom(item) }
                            .frame(width: proxy.size.width - 40)
                            .modifier(CardTurn())
                            .id(item.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
            .scrollPosition(id: $current)
        }
        .frame(height: (WindowSize.width - 40) * PostcardFormat.size.height / PostcardFormat.size.width + 8)
        // Not on short screens, where the whole page scrolls.
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            guard WindowSize.height > 750, drag.translation.height > 110,
                  abs(drag.translation.width) < drag.translation.height / 2 else { return }
            dismiss()
        })
    }

    private func details(_ card: Postcard) -> some View {
        VStack(spacing: 20) {
            PostcardCaption(card: card)
            if from == .album {
                FrontPill(layout: card.layout) { choosingFront = true }
            } else {
                AudienceLabel(isPublic: map.isPublic(card))
            }
        }
        .padding(.horizontal, 24)
    }

    private func actions(_ card: Postcard) -> some View {
        PostcardBar(card: card, publish: { Task { publishing = await model.draft(for: card) } }) {
            SaveMenu(hasOriginal: card.photoFile != nil,
                     postcard: { Task { await savePostcard(card) } },
                     art: { Task { await saveArt(card) } },
                     toned: { Task { await saveToned(card) } },
                     original: { Task { await saveOriginal(card) } }) {
                BarLabel(title: "保存", systemImage: "square.and.arrow.down")
            }
            BarButton(title: "删除", systemImage: "trash") { deleting = [card] }
                .accessibilityIdentifier("viewer-delete")
        }
        .disabled(working)
    }

    // MARK: Actions

    private func openZoom(_ card: Postcard) {
        Task { zoomed = await model.draft(for: card) }
    }

    private func compose(_ card: Postcard) async {
        guard let draft = await model.draft(for: card) else { return }
        composing = draft
    }

    /// Straight to the share sheet, as the card is.
    private func share(_ card: Postcard) async {
        model.settle(card)
        working = true
        defer { working = false }
        guard let draft = await model.draft(for: card),
              let image = PostcardExporter.image(layout: card.layout, content: model.content(for: draft, showsCode: true)) else { return }
        do {
            shared = SharedFile(url: try await PostcardExporter.shareFile(image, serial: card.serial))
        } catch {
            model.report(error)
        }
    }

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func savePostcard(_ card: Postcard) async {
        model.settle(card)
        working = true
        defer { working = false }
        guard let draft = await model.draft(for: card),
              let image = PostcardExporter.image(layout: card.layout, content: model.content(for: draft)) else {
            return model.report(PhotoSaver.SaveError.failed)
        }
        do {
            try await PhotoSaver.save(image, asPNG: true)
            show("明信片已存到相册")
        } catch {
            model.report(error)
        }
    }

    private func saveArt(_ card: Postcard) async {
        working = true
        defer { working = false }
        guard let art = await store.loadArt(for: card) else { return model.report(PhotoSaver.SaveError.failed) }
        do {
            try await PhotoSaver.save(art, asPNG: false)
            show("画面已存到相册（不带边框和文字）")
        } catch {
            model.report(error)
        }
    }

    private func saveToned(_ card: Postcard) async {
        working = true
        defer { working = false }
        do {
            guard let data = await store.tonedPhoto(for: card) else { throw PhotoSaver.SaveError.failed }
            try await PhotoSaver.save(data: data)
            show("调色照片已存到相册")
        } catch {
            model.report(error)
        }
    }

    private func saveOriginal(_ card: Postcard) async {
        working = true
        defer { working = false }
        do {
            guard let data = await store.originalPhoto(for: card) else { throw PhotoSaver.SaveError.failed }
            try await PhotoSaver.save(data: data)
            show("原图已存到相册")
        } catch {
            model.report(error)
        }
    }

    private func delete(_ card: Postcard) {
        let list = cards
        if let index = list.firstIndex(where: { $0.id == card.id }) {
            let next = index + 1 < list.count ? list[index + 1] : (index > 0 ? list[index - 1] : nil)
            withAnimation(Motion.settle) { current = next?.id }
        }
        withAnimation(Motion.settle) { model.remove([card]) }
    }

    private func show(_ text: LocalizedStringKey) {
        toastID += 1
        let id = toastID
        withAnimation(Motion.settle) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard id == toastID else { return }
            withAnimation(Motion.settle) { toast = nil }
        }
    }
}

/// The card in the viewer, drawn from the full picture so it stays sharp.
private struct ViewerCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    let card: Postcard
    var sheen: CGFloat = -0.6
    var zoom: () -> Void = {}
    @State private var art: UIImage?
    @State private var lineArt: UIImage?

    var body: some View {
        Group {
            if let art = art ?? store.cachedThumbnail(for: card) {
                ScaledPostcard(layout: card.layout, content: model.content(for: card, art: art, lineArt: lineArt))
                    .overlay(Sheen(position: sheen).allowsHitTesting(false))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.15))
                    .aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
            }
        }
        .paperDepth(2.2)
        .animation(Motion.settle, value: card.layout)
        .task(id: card.artFile) {
            if art == nil { art = await store.thumbnail(for: card) }
            // The full picture is decoded off the main thread, so swiping through the album stays smooth.
            let full = await store.loadArt(for: card)
            art = full ?? art
            if let full { await model.findFaces(for: card, art: full) }
            // The postmark's line drawing, as on the saved postcard.
            if lineArt == nil, let pixels = full?.cgImage { lineArt = await model.lineArt(for: pixels) }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: zoom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: AlbumCaption.place(card).text + " No." + String(card.serial)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { zoom() }
        .accessibilityIdentifier("viewer-card")
    }
}

/// Neighbouring cards turn away a little while they are swiped.
private struct CardTurn: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollTransition(.interactive, axis: .horizontal) { content, phase in
            content
                .rotation3DEffect(.degrees(phase.value * -24), axis: (x: 0, y: 1, z: 0),
                                  anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.55)
                .scaleEffect(1 - abs(phase.value) * 0.1)
                .opacity(1 - abs(phase.value) * 0.45)
        }
    }
}
