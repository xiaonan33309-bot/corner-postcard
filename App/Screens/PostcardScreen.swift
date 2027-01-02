import SwiftUI

/// The finished picture laid out on six fronts. Swipe to choose one (or open them all from the pill under the card),
/// then put it on the map, share it at the top right, or save it. The words are changed in 分享. Every drawing is already in the album;
/// 删除 takes it out again (with undo) and goes back to the camera.
struct PostcardScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var signature: SignatureStore
    @EnvironmentObject private var store: PostcardStore
    let draft: PostcardDraft
    @State private var layout: PostcardLayout?
    @State private var composing = false
    @State private var prompting = false
    /// Where the person was going when the map was offered on the way out.
    @State private var leaving: Exit?
    @State private var deleting: [Postcard]?
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var travellers: TravellerStore
    @State private var zooming = false
    @State private var toast: LocalizedStringKey?
    @State private var saving = false
    @State private var appeared = false
    @State private var sheen: CGFloat = -0.6
    @State private var toastID = 0
    /// The picture's position while it is being dragged, before it is saved.
    @State private var liveFocus: CGPoint?
    @State private var dragStart: CGPoint?
    /// While on, the carousel stands still and dragging the chosen card moves its picture.
    @State private var adjusting = false
    @State private var choosingFront = false

    private var current: PostcardLayout { layout ?? draft.card.layout }

    private enum Exit { case map, camera }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                // Fills the screen; on a small one, or with large text, it scrolls instead of being cut off.
                ScrollView {
                    page.frame(minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDisabled(adjusting)
            }
            bottom
        }
        .background { PostcardBackdrop(card: draft.card) }
        // While the popup asks, VoiceOver stays with it.
        .accessibilityHidden(prompting)
        .overlay {
            if prompting {
                let exit = leaving
                PublishPrompt(draft: draft, layout: current, leaving: exit != nil) { outcome in
                    withAnimation(Motion.settle) { prompting = false }
                    leaving = nil
                    if let exit, outcome != .dismissed {
                        // Said on the map: this page is on its way out.
                        if outcome == .published, exit == .map { model.notice = "已放到街角地图" }
                        // Once the popup's own changes are through: together with them, SwiftUI can miss this one.
                        return DispatchQueue.main.async { go(exit) }
                    }
                    switch outcome {
                    case .published: show("已放到街角地图")
                    case .skipped, .dismissed: break
                    }
                }
                .transition(.fade)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                QuietToast(text: toast).padding(.bottom, 200).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .modifier(SwipeBack(active: !prompting && !adjusting) { leave(to: .map) })
        // Back to the camera to try again; the undo bar can still bring the card back.
        .modifier(DeleteGuard(cards: $deleting) { model.remove($0, leavingTo: .camera) })
        .sheet(isPresented: $choosingFront) {
            FrontSheet(card: draft.card, current: current,
                       choose: { item in withAnimation(Motion.settle) { layout = item } },
                       done: { choosingFront = false }) { positionRow }
                .environmentObject(model)
                .environmentObject(store)
                .presentationDetents([.height(368)])
        }
        .sheet(isPresented: $composing) {
            ComposeSheet(draft: draft, layout: current) { shared in
                composing = false
                if shared { show("已分享") }
            }
            .environmentObject(model)
            .environmentObject(signature)
        }
        .fullScreenCover(isPresented: $zooming) {
            ZoomViewer(layout: current, content: model.content(for: draft)) { zooming = false }
        }
        .onAppear {
            if layout == nil { layout = draft.card.layout }
            withAnimation(Motion.reveal.delay(0.05)) { appeared = true }
        }
        .onChange(of: layout) { _, value in
            guard let value, value != draft.card.layout else { return }
            var card = draft.card
            card.layout = value
            model.update(card)
        }
        .sensoryFeedback(.selection, trigger: layout)
    }

    /// A card just drawn, with a place, not on the map yet: leaving it asks once whether to put it up. By then the
    /// person has seen the picture and chosen its front and words.
    private func leave(to exit: Exit) {
        choosingFront = false
        let card = draft.card
        guard card.location != nil, model.freshCards.contains(card.id), !map.isPublished(card),
              model.offeredMap.insert(card.id).inserted else { return go(exit) }
        leaving = exit
        prompting = true
    }

    private func go(_ exit: Exit) {
        switch exit {
        case .map: model.goHome()
        case .camera: model.backToCamera()
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 14)
            carousel
            pageDots.padding(.top, 12)
            PostcardCaption(card: draft.card, fresh: true)
                .padding(.horizontal, 24)
                .padding(.top, 24)
            FrontPill(layout: current) { choosingFront = true }
                .padding(.top, 20)
                .opacity(adjusting ? 0 : 1)
                .disabled(adjusting)
            Spacer(minLength: 20)
        }
    }

    private var topBar: some View {
        HStack {
            PagePill(title: "地图", systemImage: "chevron.left") { leave(to: .map) }
                .accessibilityIdentifier("back-home")
            Spacer()
            PagePill(title: "分享", systemImage: "square.and.arrow.up") { composing = true }
                .disabled(saving || adjusting)
                .accessibilityIdentifier("compose")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var carousel: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let width = proxy.size.width - 40
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(PostcardLayout.allCases) { item in
                            VStack(spacing: 0) {
                                ScaledPostcard(layout: item, content: shownContent, showsHint: true)
                                    .overlay(Sheen(position: current == item ? sheen : -0.6).allowsHitTesting(false))
                                    .clipShape(RoundedRectangle(cornerRadius: 5 * width / PostcardFormat.size.width, style: .continuous))
                                    .shadow(color: Quiet.ink.opacity(0.18), radius: 18, y: 10)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if adjusting {
                                            return
                                        } else if current == item {
                                            zooming = true
                                        } else {
                                            withAnimation(Motion.settle) { layout = item }
                                        }
                                    }
                                    // In 调整位置 mode, dragging the chosen card picks which part of the picture the window keeps.
                                    .gesture(reposition(width: width), including: adjusting && current == item ? .all : .subviews)
                            }
                            .frame(width: width)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .rotation3DEffect(.degrees(phase.value * -22), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                    .scaleEffect(1 - abs(phase.value) * 0.1)
                                    .opacity(1 - abs(phase.value) * 0.35)
                            }
                            .id(item)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(Text(item.title))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint(Text("轻点放大查看"))
                            .accessibilityAction { layout = item; zooming = true }
                            .accessibilityIdentifier("layout-\(item.rawValue)")
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                // The card's soft shadow runs past the row instead of ending in a line.
                .scrollClipDisabled()
                .scrollPosition(id: $layout)
                .scrollDisabled(adjusting)
            }
            .frame(height: cardsHeight)
            .offset(y: appeared ? 0 : 60)
            .opacity(appeared ? 1 : 0)
        }
        .onChange(of: layout) { _, _ in playSheen() }
        .onAppear { playSheen() }
    }

    private var shownContent: PostcardContent {
        var content = model.content(for: draft)
        if let liveFocus { content.focus = liveFocus }
        return content
    }

    /// What the front on screen shows now: moving it by hand starts from there.
    private var shownFocus: CGPoint { model.content(for: draft).focus(in: (layout ?? draft.card.layout).window) }

    private func reposition(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { drag in
                let start = dragStart ?? shownFocus
                if dragStart == nil { dragStart = start }
                // About one card width of finger travel crosses the whole picture.
                let reach = max(width * 0.9, 1)
                liveFocus = CGPoint(x: min(1, max(0, start.x - drag.translation.width / reach)),
                                    y: min(1, max(0, start.y - drag.translation.height / reach)))
            }
            .onEnded { _ in
                if let liveFocus { setFocus(FocusPoint(liveFocus), animated: false) }
                liveFocus = nil
                dragStart = nil
            }
    }

    private func setFocus(_ focus: FocusPoint, suggested: Bool = false, animated: Bool = true) {
        // Start from the saved card: its words or place may have come in while the subject was looked for.
        var card = store.cards.first(where: { $0.id == draft.card.id }) ?? draft.card
        guard card.focus != focus || (suggested && card.suggestedFocus != focus) else { return }
        card.focus = focus
        if suggested { card.suggestedFocus = focus }
        if animated {
            withAnimation(Motion.settle) { model.update(card) }
        } else {
            model.update(card)
        }
    }

    /// Which part of the picture the front keeps: found by the app, the middle, or moved by hand on the card.
    private var positionRow: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Quiet.rule).frame(height: 0.8)
            HStack {
                Text("画面位置").font(Quiet.body(15)).foregroundStyle(Quiet.ink).lineLimit(1)
                Spacer(minLength: 12)
                Menu {
                    Button { Task { setFocus(await model.suggestedFocus(for: draft.card, art: draft.art), suggested: true) } } label: {
                        Label("AI 推荐", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("focus-suggested")
                    Button { setFocus(.middle) } label: { Label("居中", systemImage: "viewfinder") }
                        .accessibilityIdentifier("focus-middle")
                    Button {
                        choosingFront = false
                        withAnimation(Motion.settle) { adjusting = true }
                    } label: { Label("手动调整", systemImage: "hand.draw") }
                        .accessibilityIdentifier("focus-adjust")
                } label: {
                    HStack(spacing: 6) {
                        Text(positionTitle).font(Quiet.body(15)).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11))
                    }
                    .foregroundStyle(Quiet.secondary)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("focus-menu")
            }
        }
        .sensoryFeedback(.selection, trigger: draft.card.focus)
    }

    private var positionTitle: LocalizedStringKey {
        let focus = draft.card.focus ?? .middle
        if focus == .middle { return "居中" }
        return focus == draft.card.suggestedFocus ? "AI 推荐" : "手动调整"
    }

    private var cardsHeight: CGFloat {
        let width = WindowSize.width - 40
        return width * PostcardFormat.size.height / PostcardFormat.size.width + 24
    }

    private var pageDots: some View {
        HStack(spacing: 7) {
            ForEach(PostcardLayout.allCases) { item in
                Capsule().fill(Quiet.dusk.opacity(current == item ? 1 : 0.22))
                    .frame(width: current == item ? 18 : 6, height: 6)
            }
        }
        .animation(Motion.settle, value: current)
        .accessibilityHidden(true)
    }

    /// The buttons; while the picture is moved by hand, what to do and the way back instead.
    private var bottom: some View {
        Group {
            if adjusting {
                VStack(spacing: 16) {
                    Text("在卡片上拖动画面").font(Quiet.body(15)).foregroundStyle(Quiet.ink).lineLimit(1).minimumScaleFactor(0.7)
                    DuskButton(title: "完成") { withAnimation(Motion.settle) { adjusting = false } }
                        .accessibilityIdentifier("focus-done")
                }
                .padding(.horizontal, 24)
                .padding(.top, 22).padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .modifier(BarPlate())
                .sensoryFeedback(.impact(weight: .light), trigger: dragStart != nil)
            } else {
                PostcardBar(card: draft.card, publish: { prompting = true }) {
                    SaveMenu(hasOriginal: draft.card.photoFile != nil,
                             postcard: { Task { await savePostcard() } },
                             art: { Task { await saveArt() } },
                             toned: { Task { await saveToned() } },
                             original: { Task { await saveOriginal() } }) {
                        BarLabel(title: "保存", systemImage: "square.and.arrow.down")
                    }
                    BarButton(title: "再拍一张", systemImage: "camera") { leave(to: .camera) }
                        .accessibilityIdentifier("retake")
                    BarButton(title: "删除", systemImage: "trash") { deleting = [draft.card] }
                        .accessibilityIdentifier("discard")
                }
                .disabled(saving)
            }
        }
        .offset(y: appeared ? 0 : 80)
        .opacity(appeared ? 1 : 0)
    }

    private func playSheen() {
        sheen = -0.6
        withAnimation(.easeInOut(duration: 1.1).delay(0.15)) { sheen = 1.6 }
    }

    private func savePostcard() async {
        saving = true
        defer { saving = false }
        model.settle(draft.card)
        guard let image = PostcardExporter.image(layout: current, content: model.content(for: draft)) else {
            return model.report(PhotoSaver.SaveError.failed)
        }
        do {
            try await PhotoSaver.save(image, asPNG: true)
            show("明信片已存到相册")
        } catch {
            model.report(error)
        }
    }

    private func saveArt() async {
        saving = true
        defer { saving = false }
        do {
            try await PhotoSaver.save(draft.art, asPNG: false)
            show("画面已存到相册（不带边框和文字）")
        } catch {
            model.report(error)
        }
    }

    private func saveToned() async {
        saving = true
        defer { saving = false }
        do {
            guard let data = await store.tonedPhoto(for: draft.card) else { throw PhotoSaver.SaveError.failed }
            try await PhotoSaver.save(data: data)
            show("调色照片已存到相册")
        } catch {
            model.report(error)
        }
    }

    private func saveOriginal() async {
        saving = true
        defer { saving = false }
        do {
            guard let data = await store.originalPhoto(for: draft.card) else { throw PhotoSaver.SaveError.failed }
            try await PhotoSaver.save(data: data)
            show("原图已存到相册")
        } catch {
            model.report(error)
        }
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

/// 保存: the finished postcard, the picture alone, the camera's photo in the colours of the drawing screen, or that
/// photo untouched.
struct SaveMenu<Label: View>: View {
    let hasOriginal: Bool
    let postcard: () -> Void
    let art: () -> Void
    let toned: () -> Void
    let original: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            Button(action: postcard) { SwiftUI.Label("存明信片", systemImage: "rectangle.portrait.and.arrow.forward") }
                .accessibilityIdentifier("save-postcard")
            Button(action: art) { SwiftUI.Label("存画面", systemImage: "photo") }
                .accessibilityIdentifier("save-art")
            // Imported photos are already in the library.
            if hasOriginal {
                Button(action: toned) { SwiftUI.Label("存调色照片", systemImage: "camera.filters") }
                    .accessibilityIdentifier("save-toned")
                Button(action: original) { SwiftUI.Label("存原图", systemImage: "camera") }
                    .accessibilityIdentifier("save-original")
            }
        } label: { label() }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("save-menu")
    }
}

/// A glint of light that crosses a card once when it settles.
struct Sheen: View {
    let position: CGFloat

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, .white.opacity(0.32), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 0.35)
                .rotationEffect(.degrees(20))
                .frame(height: proxy.size.height * 1.6)
                .offset(x: proxy.size.width * position - proxy.size.width * 0.18, y: -proxy.size.height * 0.3)
        }
        .blendMode(.screen)
    }
}
