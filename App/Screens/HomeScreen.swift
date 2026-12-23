import PhotosUI
import SwiftUI
import UIKit

/// The 打卡册, opened from the map's bottom bar: every check-in by month, or the pictures alone, or the places.
/// The round 拍照 button opens the camera. Before the first check-in it shows sample postcards instead.
struct HomeScreen: View {
    /// Closes the album and goes back to the map.
    var close: () -> Void = {}
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    @EnvironmentObject private var signature: SignatureStore

    enum Mode: String, CaseIterable, Identifiable {
        case postcards, pictures, places
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .postcards: return "album.mode.postcards"
            case .pictures: return "只看画面"
            case .places: return "地点"
            }
        }
    }

    @State private var mode: Mode = .postcards
    @State private var filter = AlbumFilter()
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var viewer: ViewerRequest?
    @State private var appeared = false
    @State private var working = false
    /// Card being prepared and how many, while several are saved or shared.
    @State private var batch: (done: Int, total: Int)?
    @State private var batchWork: Task<Void, Never>?
    @State private var toast: LocalizedStringKey?
    @State private var toastID = 0
    @State private var shareURLs: [URL]?
    @State private var deleting: [Postcard]?
    @State private var saveChoice = false
    @FocusState private var searchFocused: Bool
    @Namespace private var tabs

    struct ViewerRequest: Identifiable {
        let id = UUID()
        let ids: [UUID]
        let start: UUID
    }

    var body: some View {
        Group {
            if store.cards.isEmpty {
                FirstRunView(close: close)
                    .transition(.fade)
            } else {
                album
                    .transition(.fade)
            }
        }
        .modifier(SwipeBack(active: !selecting) { close() })
        .animation(Motion.settle, value: store.cards.isEmpty)
        .onChange(of: store.cards.count) { _, _ in
            selected = selected.intersection(Set(store.cards.map(\.id)))
            if store.cards.isEmpty { selecting = false }
        }
    }

    // MARK: Album

    private var album: some View {
        VStack(spacing: 0) {
            header
            modePicker.padding(.top, 18)
            sheet.padding(.top, 18)
        }
        .overlay(alignment: .bottom) {
            if let batch {
                HStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("正在准备 \(batch.done) / \(batch.total) 张")
                        .font(Typeface.kaiScaled(14, relativeTo: .callout))
                        .monospacedDigit()
                    Button { batchWork?.cancel() } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("取消"))
                    .accessibilityIdentifier("batch-cancel")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 11)
                .background(Palette.navy.opacity(0.85), in: Capsule())
                .padding(.bottom, 132)
                .transition(.fade)
                .accessibilityIdentifier("batch-progress")
            } else if let toast {
                QuietToast(text: toast).padding(.bottom, 132).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fullScreenCover(item: $viewer) { request in
            AlbumViewer(ids: request.ids, start: request.start)
                .environmentObject(model)
                .environmentObject(store)
                .environmentObject(signature)
        }
        .modifier(DeleteGuard(cards: $deleting) { cards in
            model.remove(cards)
            endSelecting()
        })
        .modifier(ErrorAlert())
        .sheet(item: Binding(get: { shareURLs.map(ShareBatch.init) }, set: { if $0 == nil { shareURLs = nil } })) { batch in
            ShareSheet(items: batch.urls) { completed in
                shareURLs = nil
                if completed { endSelecting() }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(Text("存到相册"), isPresented: $saveChoice, titleVisibility: .visible) {
            Button("存明信片") { batchWork = Task { await saveSelected(pictureOnly: false) } }
            Button("只存画面") { batchWork = Task { await saveSelected(pictureOnly: true) } }
        }
        .onAppear { withAnimation(Motion.reveal.delay(0.05)) { appeared = true } }
    }

    /// 打卡册 and its counts.
    private var albumTitle: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("打卡册")
                .font(Quiet.title(30))
                .tracking(2)
                .lineLimit(1).minimumScaleFactor(0.6)
            stats
                .font(Typeface.kaiScaled(13, relativeTo: .footnote))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(Quiet.secondary)
                .accessibilityIdentifier("album-stats")
        }
        .foregroundStyle(Quiet.ink)
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            if selecting {
                Button("取消") { endSelecting() }
                    .font(Typeface.kaiScaled(16, relativeTo: .body))
                    .foregroundStyle(Quiet.ink)
                Spacer()
                Text("已选 \(selected.count) 张")
                    .font(Typeface.kaiScaled(18, relativeTo: .headline)).bold()
                    .foregroundStyle(Quiet.ink)
                    .contentTransition(.numericText())
                Spacer()
                Button {
                    withAnimation(Motion.press) { selected = allVisibleSelected ? [] : Set(visibleCards.map(\.id)) }
                } label: {
                    Text(allVisibleSelected ? LocalizedStringKey("全不选") : LocalizedStringKey("全选"))
                }
                .font(Typeface.kaiScaled(16, relativeTo: .body))
                .foregroundStyle(Quiet.ink)
            } else {
                // As in Photos: back on the left, 选择 on the right, the large title under them.
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        WayOut.back("地图", action: close)
                            .accessibilityIdentifier("album-close")
                        Spacer(minLength: 8)
                        Button { startSelecting(with: nil) } label: {
                            Text("选择")
                                .font(Quiet.body(15))
                                .foregroundStyle(Quiet.ink)
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 16)
                                .frame(minHeight: 42)
                                .background(Quiet.card, in: Capsule())
                                .shadow(color: Quiet.ink.opacity(0.07), radius: 8, y: 3)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityIdentifier("select")
                    }
                    albumTitle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .frame(minHeight: 72, alignment: .bottom)
    }

    private var stats: Text {
        let since = store.cards.map(\.created).min() ?? Date()
        // In parts, so that each number gets its own singular or plural.
        return Text("\(store.cards.count) 张") + Text(verbatim: " · ") + Text("\(AlbumIndex.placeCount(store.cards)) 处街角")
            + Text(verbatim: " · ") + Text("自 \(PostcardFormat.dotted(since))")
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases) { item in
                Button {
                    withAnimation(Motion.settle) { mode = item }
                } label: {
                    Text(item.title)
                        .font(Typeface.kaiScaled(14, relativeTo: .subheadline))
                        .foregroundStyle(mode == item ? .white : Quiet.ink)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if mode == item { Capsule().fill(Quiet.dusk).matchedGeometryEffect(id: "mode", in: tabs) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
                .accessibilityIdentifier("mode-" + item.rawValue)
            }
        }
        .padding(3)
        .background(Quiet.card, in: Capsule())
        .shadow(color: Quiet.ink.opacity(0.07), radius: 10, y: 4)
        .padding(.horizontal, 22)
        .sensoryFeedback(.selection, trigger: mode)
    }

    private var sheet: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
        return ZStack(alignment: .bottom) {
            // The album page lifts off the sky: a soft shadow above its top edge and a lit rim.
            shape.fill(AlbumPaper.sheet)
                .shadow(color: Quiet.ink.opacity(0.08), radius: 18, y: -4)
                .ignoresSafeArea(edges: .bottom)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    tools.padding(.bottom, 14)
                    switch mode {
                    case .postcards: months(columns: 2)
                    case .pictures: months(columns: 3)
                    case .places: places
                    }
                    if visibleCards.isEmpty { noMatches }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 120)
            }
            .scrollDismissesKeyboard(.immediately)
            .clipShape(shape)
            bottomBar
        }
        .environment(\.colorScheme, .light)
        .offset(y: appeared ? 0 : 280)
        .opacity(appeared ? 1 : 0)
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The search field is always there, at the top of the list.
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(AlbumPaper.muted)
                TextField("找地名或写过的话", text: $filter.query)
                    .font(Typeface.kaiScaled(15))
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .accessibilityIdentifier("search-field")
                if !filter.query.isEmpty {
                    Button { withAnimation(Motion.settle) { filter.query = "" } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(AlbumPaper.faint).frame(width: 32, height: 40)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("清除"))
                }
            }
            .padding(.leading, 12).padding(.trailing, 4)
            .frame(minHeight: 40)
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AlbumPaper.border, lineWidth: 0.8))
            HStack(spacing: 8) {
                filterMenu
                if filter.isActive {
                    Button {
                        withAnimation(Motion.settle) {
                            let query = filter.query
                            filter = AlbumFilter()
                            filter.query = query
                        }
                    } label: {
                        Text("清除").font(Typeface.kaiScaled(13)).foregroundStyle(Palette.postBlue)
                    }
                }
                Spacer()
                if filter.isActive || !filter.query.isEmpty {
                    Text("\(visibleCards.count) 张").font(Typeface.kaiScaled(12)).foregroundStyle(AlbumPaper.muted)
                }
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker(selection: $filter.sky) {
                Text("全部时间").tag(SkyTime?.none)
                ForEach(SkyTime.allCases) { sky in Text(sky.title).tag(SkyTime?.some(sky)) }
            } label: { Text("时间") }
            .pickerStyle(.menu)
            Picker(selection: $filter.layout) {
                Text("全部版式").tag(PostcardLayout?.none)
                ForEach(PostcardLayout.allCases) { layout in Text(layout.title).tag(PostcardLayout?.some(layout)) }
            } label: { Text("版式") }
            .pickerStyle(.menu)
            Toggle("只看自己写过字的", isOn: $filter.writtenOnly)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 12, weight: .semibold))
                Text(filterTitle).font(Typeface.kaiScaled(12.5, relativeTo: .caption))
            }
            .foregroundStyle(filter.isActive ? .white : Palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(filter.isActive ? AnyShapeStyle(Palette.postBlue) : AnyShapeStyle(Color.white), in: Capsule())
            .overlay(Capsule().strokeBorder(filter.isActive ? Color.clear : AlbumPaper.border, lineWidth: 0.8))
        }
        .accessibilityIdentifier("filter")
    }

    private var filterTitle: LocalizedStringKey {
        var parts: [String] = []
        if let sky = filter.sky { parts.append(String(localized: sky.titleResource)) }
        if let layout = filter.layout { parts.append(String(localized: layout.titleResource)) }
        if filter.writtenOnly { parts.append(String(localized: "自己写过字的")) }
        return parts.isEmpty ? "筛选：全部" : "筛选：\(parts.joined(separator: " · "))"
    }

    private var visibleCards: [Postcard] { store.cards.filter { filter.matches($0) } }

    private var allVisibleSelected: Bool {
        !visibleCards.isEmpty && visibleCards.allSatisfy { selected.contains($0.id) }
    }

    private func months(columns: Int) -> some View {
        let grid = Array(repeating: GridItem(.flexible(), spacing: columns == 2 ? 14 : 6), count: columns)
        return LazyVStack(alignment: .leading, spacing: 26) {
            ForEach(Array(AlbumIndex.months(visibleCards).enumerated()), id: \.element.id) { index, month in
                VStack(alignment: .leading, spacing: 14) {
                    AlbumMonthHeader(month: month)
                    LazyVGrid(columns: grid, spacing: columns == 2 ? 18 : 6) {
                        ForEach(month.cards) { card in
                            tile(card, pictureOnly: columns != 2)
                        }
                    }
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 24)
                .animation(Motion.reveal.delay(0.08 + Double(min(index, 4)) * 0.04), value: appeared)
            }
        }
    }

    private func tile(_ card: Postcard, pictureOnly: Bool) -> some View {
        Button {
            if selecting {
                toggle(card)
            } else {
                viewer = ViewerRequest(ids: visibleCards.map(\.id), start: card.id)
            }
        } label: {
            if pictureOnly {
                AlbumArtTile(card: card, selecting: selecting, selected: selected.contains(card.id))
            } else {
                AlbumCardTile(card: card, selecting: selecting, selected: selected.contains(card.id))
            }
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .accessibilityLabel(Text(verbatim: AlbumCaption.place(card).text + " No." + String(card.serial)))
        .accessibilityAddTraits(selected.contains(card.id) ? .isSelected : [])
        .accessibilityIdentifier("card-\(card.serial)")
        .contextMenu {
            Button { batchWork = Task { await share([card]) } } label: { Label("分享", systemImage: "square.and.arrow.up") }
            Button { startSelecting(with: card) } label: { Label("选择", systemImage: "checkmark.circle") }
            Button(role: .destructive) { deleting = [card] } label: { Label("删除这张", systemImage: "trash") }
        }
    }

    private var places: some View {
        LazyVStack(spacing: 0) {
            ForEach(AlbumIndex.places(visibleCards)) { place in
                let ids = Set(place.cards.map(\.id))
                let chosen = !ids.isEmpty && ids.isSubset(of: selected)
                Button {
                    if selecting {
                        // In selection mode a place picks (or drops) all of its cards.
                        if chosen { selected.subtract(ids) } else { selected.formUnion(ids) }
                    } else if let first = place.cards.first {
                        viewer = ViewerRequest(ids: place.cards.map(\.id), start: first.id)
                    }
                } label: {
                    AlbumPlaceRow(place: place, selection: selecting ? chosen : nil)
                }
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .buttonStyle(PressableStyle(scale: 0.98))
                .accessibilityIdentifier(place.name == nil ? "place-unnamed" : "place-row")
            }
        }
    }

    private var noMatches: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.stack").font(.system(size: 30, weight: .light))
            Text("没有符合的明信片").font(Typeface.kaiScaled(16))
        }
        .foregroundStyle(AlbumPaper.muted)
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private var bottomBar: some View {
        HStack(alignment: .center) {
            if selecting {
                PaperBarButton(title: "存到相册", systemImage: "square.and.arrow.down") { saveChoice = true }
                    .accessibilityIdentifier("batch-save")
                Spacer()
                PaperBarButton(title: "一起分享", systemImage: "square.and.arrow.up") { batchWork = Task { await share(chosen) } }
                    .accessibilityIdentifier("batch-share")
                Spacer()
                PaperBarButton(title: "删除", systemImage: "trash", tint: AlbumPaper.danger) { deleting = chosen }
                    .accessibilityIdentifier("batch-delete")
            } else {
                Spacer()
                HomeShutter { model.openCamera() }
                    .offset(y: -8)
                Spacer()
            }
        }
        .disabled(working || (selecting && selected.isEmpty))
        .opacity(selecting && selected.isEmpty ? 0.5 : 1)
        .padding(.horizontal, 26)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(AlbumPaper.sheet.opacity(0.97).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(AlbumPaper.rule).frame(height: 0.8) }
        .animation(Motion.settle, value: selecting)
    }

    // MARK: Selection

    private func startSelecting(with card: Postcard?) {
        withAnimation(Motion.settle) {
            selecting = true
            selected = card.map { [$0.id] } ?? []
        }
    }

    private func toggle(_ card: Postcard) {
        if selected.contains(card.id) { selected.remove(card.id) } else { selected.insert(card.id) }
    }

    private func endSelecting() {
        withAnimation(Motion.settle) {
            selecting = false
            selected = []
        }
    }

    private var chosen: [Postcard] { store.cards.filter { selected.contains($0.id) } }

    private func saveSelected(pictureOnly: Bool) async {
        working = true
        defer {
            working = false
            batch = nil
        }
        var saved = 0
        do {
            if pictureOnly {
                let cards = chosen
                for (index, card) in cards.enumerated() {
                    try Task.checkCancellation()
                    batch = (index + 1, cards.count)
                    guard let art = await store.loadArt(for: card) else { continue }
                    try await PhotoSaver.save(art, asPNG: false)
                    saved += 1
                }
            } else {
                try await AlbumExport.each(chosen, model: model, showsCode: false,
                                           progress: { batch = ($0, $1) }) { _, image in
                    try await PhotoSaver.save(image, asPNG: true)
                    saved += 1
                }
            }
            show("已存 \(saved) 张到相册")
            endSelecting()
        } catch is CancellationError {
            // Stopped by the person: what was saved so far is in the library.
            if saved > 0 { show("已存 \(saved) 张到相册") }
        } catch {
            model.report(error)
        }
    }

    private func share(_ cards: [Postcard]) async {
        working = true
        defer {
            working = false
            batch = nil
        }
        do {
            shareURLs = try await AlbumExport.shareFiles(cards, model: model, progress: { batch = ($0, $1) })
        } catch is CancellationError {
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

    private struct ShareBatch: Identifiable {
        let urls: [URL]
        var id: String { urls.map(\.lastPathComponent).joined() }
    }
}

/// Before the first check-in: sample postcards to swipe through, and the way into the camera.
struct FirstRunView: View {
    @EnvironmentObject private var model: AppModel
    var close: () -> Void = {}

    private var firstRunTitle: some View {
        Text("打卡册")
            .font(Quiet.title(30))
            .tracking(3)
            .lineLimit(1).fixedSize()
    }
    @State private var page: String? = SamplePostcard.all.first?.id
    @State private var arts: [String: UIImage] = [:]
    @State private var zoomed: SamplePostcard?
    @State private var pickedItem: PhotosPickerItem?
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                WayOut.back("地图", action: close)
                    .accessibilityIdentifier("album-close")
                    .padding(.bottom, 4)
                firstRunTitle
                Text("拍下一处街角，画成动画里的样子，写几句话，寄给想念的人。")
                    .font(Typeface.kaiScaled(15, relativeTo: .body))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Quiet.secondary)
            }
            .foregroundStyle(Quiet.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 12)

            samples
                .padding(.top, 16)
            steps
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Spacer(minLength: 12)

            VStack(spacing: 12) {
                HomeShutter { model.openCamera() }
                PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                    Label("从相册选一张", systemImage: "photo")
                        .font(Typeface.kaiScaled(13.5, relativeTo: .callout))
                        .foregroundStyle(Quiet.ink)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .background(Quiet.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Quiet.rule, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("first-import")
            }
            .padding(.bottom, 14)
            .offset(y: appeared ? 0 : 60)
            .opacity(appeared ? 1 : 0)
        }
        .task { await loadArts() }
        .fullScreenCover(item: $zoomed) { sample in
            if let art = arts[sample.id] { ZoomViewer(layout: sample.layout, content: sample.content(art: art)) { zoomed = nil } }
        }
        .onAppear { withAnimation(Motion.reveal.delay(0.1)) { appeared = true } }
        .modifier(PhotoImport(item: $pickedItem))
    }

    /// How a postcard comes to be, in three short steps, each an icon over two or four words.
    private var steps: some View {
        HStack(spacing: 0) {
            step(1, "拍下街角", systemImage: "camera.viewfinder")
            arrow
            step(2, "画成动画", systemImage: "paintbrush.pointed")
            arrow
            step(3, "写信寄出", systemImage: "envelope")
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .quietCard(radius: 20)
        .offset(y: appeared ? 0 : 50)
        .opacity(appeared ? 1 : 0)
    }

    private var arrow: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .light))
            .foregroundStyle(Quiet.faint)
            .padding(.bottom, 18)
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: 7) {
            QuietGlyph(systemImage: systemImage, size: 17, plate: 40)
                .overlay(alignment: .topTrailing) {
                    Text(verbatim: "\(number)")
                        .font(Quiet.mono(9.5))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(Quiet.dusk, in: Circle())
                        .offset(x: 3, y: -3)
                }
            Text(title)
                .font(Quiet.body(12.5))
                .foregroundStyle(Quiet.ink.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private var samples: some View {
        VStack(spacing: 14) {
            GeometryReader { proxy in
                let width = proxy.size.width - 36
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(SamplePostcard.all) { sample in
                            card(sample)
                                .frame(width: width)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .rotation3DEffect(.degrees(phase.value * -24), axis: (x: 0, y: 1, z: 0),
                                                          anchor: phase.value < 0 ? .trailing : .leading, perspective: 0.55)
                                        .scaleEffect(1 - abs(phase.value) * 0.1)
                                        .opacity(1 - abs(phase.value) * 0.4)
                                }
                                .id(sample.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, 18, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabled()
                .scrollPosition(id: $page)
            }
            .frame(height: (WindowSize.width - 36) * PostcardFormat.size.height / PostcardFormat.size.width + 30)
            .offset(y: appeared ? 0 : 40)
            .opacity(appeared ? 1 : 0)

            HStack(spacing: 7) {
                ForEach(SamplePostcard.all) { sample in
                    Capsule().fill(Quiet.dusk.opacity(page == sample.id ? 1 : 0.25))
                        .frame(width: page == sample.id ? 18 : 6, height: 6)
                }
            }
            .animation(Motion.settle, value: page)
            .accessibilityHidden(true)
            if let index = SamplePostcard.all.firstIndex(where: { $0.id == page }) {
                (Text("样例 \(index + 1) / \(SamplePostcard.all.count) · ") + Text(SamplePostcard.all[index].layout.title))
                    .font(Typeface.kaiScaled(13, relativeTo: .footnote))
                    .foregroundStyle(Quiet.secondary)
                    .contentTransition(.opacity)
            }
        }
    }

    private func card(_ sample: SamplePostcard) -> some View {
        Group {
            if let art = arts[sample.id] {
                ScaledPostcard(layout: sample.layout, content: sample.content(art: art))
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.2))
                    .aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
            }
        }
        .paperDepth(2.2)
        .overlay(alignment: .topLeading) {
            Text("样例")
                .font(Typeface.kaiScaled(11, relativeTo: .caption2))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Palette.navy.opacity(0.6), in: Capsule())
                .padding(8)
        }
        .contentShape(Rectangle())
        .onTapGesture { if arts[sample.id] != nil { zoomed = sample } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("样例明信片"))
        .accessibilityIdentifier("sample-" + sample.id)
    }

    private func loadArts() async {
        for sample in SamplePostcard.all where arts[sample.id] == nil {
            let image = await Task.detached(priority: .userInitiated) { sample.art }.value
            if let image { arts[sample.id] = image }
        }
    }
}
