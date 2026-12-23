import SwiftUI
import UIKit

/// 街角公约: what may go on the map and what happens to reports.
struct RulesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WayOut { dismiss() }.padding(.bottom, 6).accessibilityIdentifier("rules-close")
                Eyebrow(text: "Street Corner Rules")
                Text("街角公约").font(Quiet.title(24)).foregroundStyle(Quiet.ink)
                rule("photo.on.rectangle", "只放明信片画面，不放原照片，不带精确位置。")
                rule("person.crop.circle.badge.xmark", "不拍别人的脸和车牌，不写联系方式。")
                rule("hand.raised", "不发让人不舒服的内容。被举报的明信片会马上对举报人隐藏，三次举报后对所有人隐藏，24 小时内处理。")
                rule("arrow.uturn.backward", "随时可以在「我的」里撤回一张或全部。")
            }
            .padding(22)
        }
        .background(Quiet.mist.ignoresSafeArea())
    }

    private func rule(_ systemImage: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(Quiet.dusk).frame(width: 24)
            Text(text).font(Quiet.body(14.5)).foregroundStyle(Quiet.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The one way a postcard goes up: words and picture checked on the phone, the finished front rendered without its
/// QR code, the place coarsened to the chosen precision, then handed to the map service.
@MainActor
enum MapPublishing {
    /// The postcard as other people will see it. 只到城市 takes the street off the picture too, not only off the map.
    static func content(draft: PostcardDraft, precision: SharePrecision, city: String?, model: AppModel) -> PostcardContent {
        var content = model.content(for: draft)
        content.showsCode = false
        if precision == .city { content.place = city ?? "" }
        return content
    }

    static func publish(draft: PostcardDraft, layout: PostcardLayout, precision: SharePrecision, city: String?,
                        model: AppModel, map: SharedMapModel, travellers: TravellerStore,
                        progress: @escaping @MainActor (PublishStage) -> Void) async throws {
        // Leaving the app or locking the screen does not cut the upload off at once.
        var background = UIBackgroundTaskIdentifier.invalid
        func endBackground() {
            guard background != .invalid else { return }
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        background = UIApplication.shared.beginBackgroundTask(withName: "Upload") { endBackground() }
        defer { endBackground() }
        progress(.checking)
        guard let traveller = travellers.traveller, let location = draft.card.location else { throw SharedMapError.unavailable }
        var city = city
        if precision == .city, city == nil { city = await PlaceFinder.city(for: location) }
        let content = content(draft: draft, precision: precision, city: city, model: model)
        // The picture-only front carries no words, so there are none to check on it.
        var words = [content.place]
        if layout != .fullBleed {
            words.append(content.message)
            if content.showsSignature, content.signatureImage == nil { words.append(content.signatureName) }
        }
        if words.contains(where: ContentFilter.isBlocked) { throw SharedMapError.blockedWords }
        // Both the drawing and the photo behind it: a drawing can hide what the photo shows.
        let photo = await model.store.originalPhoto(for: draft.card)
        guard await PictureCheck.isFit(drawing: draft.art.cgImage, photo: photo) else { throw SharedMapError.blockedPicture }
        try Task.checkCancellation()
        progress(.preparing)
        // The new step is on screen before the picture is drawn on the main thread.
        try await Task.sleep(for: .milliseconds(120))
        guard let image = PostcardExporter.image(layout: layout, content: content, width: 1600) else { throw SharedMapError.unavailable }
        let point = Coarsening.coarse(MapPoint(latitude: location.latitude, longitude: location.longitude), precision: precision)
        let upload = SharedUpload(localID: draft.card.id, image: image, layout: layout, place: content.place,
                                  point: point, taken: draft.card.created, traveller: traveller)
        var card = draft.card
        card.layout = layout
        progress(.uploading(0))
        try await map.publish(upload, precision: precision, stamp: card.mapStamp) { part in
            Task { @MainActor in progress(.uploading(part)) }
        }
        progress(.arrived)
    }
}

/// 放到街角地图, everywhere in the app: a small popup with the postcard as it will be seen, how exactly its place is
/// shown, and one button. It opens from a card's 放到地图 button, and once by itself when the person leaves a new
/// postcard. A card already up can be updated here; taking it off is in 我的. Putting it up counts as agreeing to the 街角公约.
struct PublishPrompt: View {
    enum Outcome { case published, skipped, dismissed }

    let draft: PostcardDraft
    let layout: PostcardLayout
    /// Asked on the way out of a new postcard: the second button skips this card instead of closing the popup.
    var leaving = false
    let done: (Outcome) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var travellers: TravellerStore
    @EnvironmentObject private var images: MapImages
    @AppStorage("map.precision") private var precisionRaw = SharePrecision.block.rawValue
    @State private var showingRules = false
    /// The postcard is on its way up.
    @State private var stage: PublishStage?
    @State private var upload: Task<Void, Never>?
    @State private var problem: String?
    @State private var shown = false
    /// The city's name for 只到城市, looked up when that is chosen.
    @State private var city: String?

    private var precision: SharePrecision { SharePrecision(rawValue: precisionRaw) ?? .block }
    private var entry: SharedMapModel.PublishedEntry? { map.entry(for: draft.card) }
    private var working: Bool { stage != nil }
    private var hasPlace: Bool { draft.card.location != nil }

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 0.38 : 0).ignoresSafeArea()
                .onTapGesture { if !working { finish(.dismissed) } }
                .accessibilityHidden(true)
            card
                .padding(.horizontal, 22)
                .scaleEffect(shown ? 1 : 0.92)
                .opacity(shown ? 1 : 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onAppear {
            model.settle(draft.card)
            withAnimation(Motion.settle) { shown = true }
        }
        .task(id: precisionRaw) {
            guard precision == .city, city == nil, let location = draft.card.location else { return }
            city = await PlaceFinder.city(for: location)
        }
        .sheet(isPresented: $showingRules) { RulesSheet().presentationDetents([.medium, .large]) }
        .environment(\.colorScheme, .light)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Eyebrow(text: "Street Corner Map")
                    Text(entry == nil ? LocalizedStringKey("放到街角地图？") : LocalizedStringKey("这张在街角地图上"))
                        .font(Quiet.title(23))
                        .foregroundStyle(Quiet.ink)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 8)
                if let traveller = travellers.traveller {
                    InitialStamp(nickname: traveller.nickname, size: 38)
                }
            }

            ScaledPostcard(layout: layout, content: MapPublishing.content(draft: draft, precision: precision, city: city, model: model))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: Quiet.ink.opacity(0.16), radius: 14, y: 7)
                .padding(.top, 16)
                .accessibilityIdentifier("prompt-card")

            if let stage {
                UploadJourney(stage: stage).padding(.top, 14)
                secondButton("取消", identifier: "upload-cancel") { upload?.cancel() }
                    .padding(.top, 6)
                    .opacity(stage == .arrived ? 0 : 1)
                    .disabled(stage == .arrived)
            } else {
                choices
            }
        }
        .padding(20)
        .background(Quiet.paper, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 30, y: 14)
    }

    /// How exactly the place is shown, the rules, what went wrong, and the buttons.
    @ViewBuilder private var choices: some View {
        Group {
            if hasPlace {
                precisionPicker.padding(.top, 16)
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield").font(.system(size: 12, weight: .light))
                    Text("放上去即同意街角公约").lineLimit(1).minimumScaleFactor(0.7)
                    Button { showingRules = true } label: {
                        Image(systemName: "info.circle").font(.system(size: 13, weight: .light))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("街角公约"))
                    .accessibilityIdentifier("prompt-rules")
                }
                .font(Quiet.body(12))
                .foregroundStyle(Quiet.secondary)
                .padding(.top, 10)
            } else {
                Label("这张没有记录位置，放不到地图上", systemImage: "location.slash")
                    .font(Quiet.body(13))
                    .foregroundStyle(Quiet.secondary)
                    .padding(.top, 16)
                    .accessibilityIdentifier("prompt-no-place")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(Quiet.body(13))
                    .foregroundStyle(Quiet.postmark)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .accessibilityIdentifier("prompt-problem")
            }
            buttons.padding(.top, 12)
        }
    }

    @ViewBuilder private var buttons: some View {
        if entry != nil {
            if hasPlace {
                DuskButton(title: "更新地图上的这张", systemImage: "arrow.triangle.2.circlepath", enabled: !working) { publish() }
                    .accessibilityIdentifier("prompt-publish")
            }
            secondButton("关闭") { finish(.dismissed) }
        } else {
            if hasPlace {
                DuskButton(title: "放上去", systemImage: "map", enabled: !working && travellers.traveller != nil) { publish() }
                    .accessibilityIdentifier("prompt-publish")
            }
            secondButton(leaving ? "这次不放" : "关闭") { finish(leaving ? .skipped : .dismissed) }
        }
    }

    /// The second button: as large as the solid one above it, in white.
    private func secondButton(_ title: LocalizedStringKey, identifier: String = "prompt-skip", action: @escaping () -> Void) -> some View {
        GhostButton(title: title, tint: Quiet.dusk, tall: true, action: action)
            .padding(.top, 10)
            .accessibilityIdentifier(identifier)
    }

    private var precisionPicker: some View {
        HStack(spacing: 8) {
            ForEach(SharePrecision.allCases, id: \.self) { item in
                Button { precisionRaw = item.rawValue } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item == .block ? "square.grid.3x3" : "building.2")
                            .font(.system(size: 13, weight: .light))
                        Text(item == .block ? LocalizedStringKey("街区附近") : LocalizedStringKey("只到城市"))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .font(Quiet.body(14))
                    .foregroundStyle(precision == item ? Quiet.ink : Quiet.secondary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background {
                        if precision == item {
                            Capsule().fill(Quiet.card).shadow(color: Quiet.ink.opacity(0.10), radius: 4, y: 1)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.97))
                .accessibilityAddTraits(precision == item ? .isSelected : [])
                .accessibilityIdentifier("prompt-precision-" + item.rawValue)
            }
        }
        .padding(4)
        .background(Quiet.mist, in: Capsule())
    }

    private func publish() {
        guard !working else { return }
        problem = nil
        withAnimation(Motion.settle) { stage = .checking }
        upload = Task {
            do {
                try await MapPublishing.publish(draft: draft, layout: layout, precision: precision, city: city,
                                                model: model, map: map, travellers: travellers) { next in
                    // Reports can overtake each other; the plane never flies back.
                    guard let now = stage, next.fraction >= now.fraction else { return }
                    stage = next
                }
                images.forget(draft.card.id.uuidString)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                // Long enough to see that it arrived.
                try? await Task.sleep(for: .seconds(1.1))
                finish(.published)
            } catch {
                if !Task.isCancelled { problem = SharedMapError.text(for: error) }
                withAnimation(Motion.settle) { stage = nil }
            }
        }
    }

    private func finish(_ outcome: Outcome) {
        // At once: the popup fades out with its screen's own transition, and nothing is left to a later moment.
        withAnimation(Motion.settle) { shown = false }
        done(outcome)
    }
}

/// Deleting always asks first, as in Photos; when a card is also on the 街角地图, what to do with the public copy too.
struct DeleteGuard: ViewModifier {
    @Binding var cards: [Postcard]?
    let delete: ([Postcard]) -> Void
    @EnvironmentObject private var map: SharedMapModel
    @EnvironmentObject private var model: AppModel

    /// Some of the cards waiting for an answer are public.
    private var isPublic: Bool { cards.map { $0.contains(where: map.isPublished) } ?? false }

    private var title: Text {
        isPublic ? Text("这张还公开在街角地图上") : Text("删除这 \(cards?.count ?? 0) 张明信片？")
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: Binding(get: { cards != nil }, set: { if !$0 { cards = nil } }),
                                titleVisibility: .visible, presenting: cards) { list in
                if list.contains(where: map.isPublished) {
                    Button("删除，并从地图撤回", role: .destructive) {
                        Task {
                            do {
                                try await map.withdrawAll(list.compactMap(map.entry(for:)))
                                delete(list)
                            } catch {
                                // Still public: the card stays, so it can be withdrawn later.
                                model.error = SharedMapError.text(for: error)
                            }
                        }
                    }
                    .accessibilityIdentifier("delete-and-withdraw")
                    Button("只从本机删除", role: .destructive) { delete(list) }
                } else {
                    Button("删除", role: .destructive) { delete(list) }
                        .accessibilityIdentifier("delete-confirm")
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("删除后 5 秒内可以撤销。已经存到相册或分享出去的不受影响。")
            }
    }
}
