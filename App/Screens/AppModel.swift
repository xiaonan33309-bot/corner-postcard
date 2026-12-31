import SwiftUI
import UIKit
import Vision

/// The open postcard: the saved record plus the images it is drawn from.
struct PostcardDraft: Identifiable, Equatable {
    var card: Postcard
    let art: UIImage
    let lineArt: UIImage?

    var id: UUID { card.id }

    static func == (lhs: PostcardDraft, rhs: PostcardDraft) -> Bool { lhs.card == rhs.card }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        /// The album, which is also where the app opens.
        case home
        case camera
        case developing(photo: UIImage)
        case postcard(PostcardDraft)
    }

    @Published var phase: Phase = .home {
        didSet {
            // The announcement goes out before the value changes. When SwiftUI redraws in between (several animated
            // changes at once), it draws the old screen and never hears of the new one: so once more, afterwards.
            DispatchQueue.main.async { self.objectWillChange.send() }
        }
    }
    /// At the camera or waiting for a drawing: nothing may lie over the picture or take the memory it needs.
    var isOccupied: Bool {
        switch phase {
        case .camera, .developing: return true
        case .home, .postcard: return false
        }
    }
    @Published private(set) var progress: Double = 0
    @Published var error: String? { didSet { if error == nil { errorNeedsSettings = false } } }
    /// The error is a permission the person can switch on: the alert offers the way there.
    @Published var errorNeedsSettings = false
    /// A short confirmation shown on the map, for something done on the screen just left.
    @Published var notice: LocalizedStringKey?
    /// The screens that can show `error`, the one on top last (see ErrorAlert).
    @Published fileprivate(set) var errorScreens: [UUID] = []
    /// The drawing on screen failed: its photo is safe on disk, and the drawing screen offers to try again.
    @Published private(set) var failedShot: PendingShot?
    /// Photos whose drawing never finished, from before the app was closed.
    @Published private(set) var waitingShots: [PendingShot] = []
    /// Cards drawn since the app opened: only these are offered to the map when the person leaves them.
    private(set) var freshCards: Set<Postcard.ID> = []
    /// Set when a picture has finished drawing, for the reveal before the postcards appear.
    @Published private(set) var finishedArt: UIImage?
    /// Cards just removed from the album, which can still be put back for a few seconds.
    @Published private(set) var pendingUndo: PendingUndo?

    struct PendingUndo: Identifiable, Equatable {
        let id = UUID()
        let removed: PostcardStore.Removed
    }

    let store: PostcardStore
    let signature: SignatureStore
    var renderer: any AnimeRendering
    /// Writes the default message of a new postcard from its photo; nil when the app has none for this language.
    var messageWriter: (any MessageWriting)?
    let location: LocationService
    private var work: Task<Void, Never>?
    /// Keeps the shown progress moving while the model works, which reports nothing until it is done.
    private var creep: Task<Void, Never>?
    private let shots: PendingShots
    private var shot: PendingShot?
    /// The drawing failed while the app was away, where iOS stops the drawing hardware; it starts again on return.
    private var failedAway = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Where developing started (the album or the camera), to go back there on cancel or failure.
    private var developOrigin: Phase = .camera
    /// The photo behind the newest card, kept in memory only, so "换一句" writes from the real photo.
    private var sourcePhoto: (id: Postcard.ID, image: CGImage)?
    private var naming = false
    /// A card was saved while a pass was running; run another pass after it.
    private var namingAgain = false
    /// Cards whose spot the geocoder had no name for; not asked again until the next launch.
    private var unnamable: Set<Postcard.ID> = []
    /// Finds the subject of a photo. Tests put in slow ones.
    var subjectFinder: @Sendable (CGImage) -> FocusPoint? = { AppModel.subjectFocus(in: $0) }
    /// Finds the faces in a picture.
    var faceFinder: @Sendable (CGImage) -> [FaceBox] = { AppModel.faces(in: $0) }
    /// Cards the person has begun to share, save or put on the map: the app adds nothing to them by itself any more.
    private var settled: Set<Postcard.ID> = []

    init(store: PostcardStore? = nil, signature: SignatureStore? = nil,
         renderer: any AnimeRendering = AnimeRenderers.preferred,
         messageWriter: (any MessageWriting)? = MessageWriter.forCurrentLanguage) {
        let store = store ?? PostcardStore()
        self.store = store
        shots = PendingShots(directory: store.directory.appendingPathComponent("Pending", isDirectory: true))
        self.signature = signature ?? SignatureStore()
        self.renderer = renderer
        self.messageWriter = messageWriter
        location = LocationService()
        waitingShots = shots.all()
    }

    /// A model update was installed: the next photo uses the new models. A drawing already running keeps the
    /// renderer it started with. Renderers that tests put in are kept.
    func reloadModels() {
        LoadedModels.releaseAll()
        if AnimeRenderers.isStandard(renderer) { renderer = AnimeRenderers.preferred }
        if messageWriter == nil || messageWriter is MessageWriter { messageWriter = MessageWriter.forCurrentLanguage }
    }

    /// Draws the photo, saves it as a new check-in and opens its postcards.
    /// `original` is the camera's own file for the photo, kept with the card for "存原图"; `date` is when an imported
    /// photo was taken. The photo is on disk before the drawing starts, so nothing that goes wrong can lose it.
    func develop(_ photo: CGImage, original: Data? = nil, look: ToneLook? = nil, at place: GeoPoint? = nil, date: Date? = nil) {
        let shot = PendingShot(created: date ?? Date(), location: place, look: look)
        draw(photo, shot: shot, original: original, isNew: true)
    }

    private func draw(_ photo: CGImage, shot: PendingShot, original: Data?, isNew: Bool) {
        work?.cancel()
        if case .developing = phase {} else { developOrigin = phase == .home ? .home : .camera }
        self.shot = shot
        failedShot = nil
        failedAway = false
        waitingShots.removeAll { $0.id == shot.id }
        progress = 0
        reported = 0
        finishedArt = nil
        phase = .developing(photo: UIImage(cgImage: photo))
        keepAlive()
        startCreeping()
        let shots = shots
        let renderer = renderer
        let writer = messageWriter
        // The message is written from the real photo while the picture is drawn; the user can change it later.
        let message = Task.detached(priority: .utility) { () -> String? in
            guard let writer else { return nil }
            return await Self.apart { writer.message(for: photo) }
        }
        // Where the subject is, so the wide fronts keep it instead of the plain middle.
        let find = subjectFinder
        let subject = Task.detached(priority: .utility) { await Self.apart { find(photo) } }
        // Where the faces are, so the postmark keeps off them. The drawing keeps everything in its place.
        let look = faceFinder
        let faces = Task.detached(priority: .utility) { await Self.apart { look(photo) } }
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor in self?.advance(value) }
        }
        work = Task { [weak self] in
            do {
                if isNew {
                    // Without room for the photo the postcard has none either; the drawing goes on and says so.
                    await Task.detached(priority: .userInitiated) { try? shots.keep(shot, photo: photo, original: original) }.value
                }
                let art = try await withTaskCancellationHandler {
                    // Not while a downloaded model is being prepared: both together need too much memory.
                    try await ModelGate.shared.run { try await renderer.render(photo, progress: report) }
                } onCancel: {
                    message.cancel()
                    subject.cancel()
                    faces.cancel()
                }
                try Task.checkCancellation()
                // Encoding the full-size drawing takes a moment: do it off the main thread.
                let encoded = await Task.detached(priority: .userInitiated) { PostcardStore.encoded(art) }.value
                // Nothing is saved once the person has cancelled.
                try Task.checkCancellation()
                guard let self else { return }
                // Saved at once: the words and the subject are added when they are ready, usually long before this.
                let card = try self.store.add(art: art, encoded: encoded, original: original, look: shot.look, date: shot.created,
                                              location: shot.location)
                self.complete(card.id, size: CGSize(width: art.width, height: art.height), message: message, subject: subject,
                              faces: faces)
                self.sourcePhoto = (card.id, photo)
                self.freshCards.insert(card.id)
                shots.remove(shot)
                self.shot = nil
                self.creep?.cancel()
                self.letGo()
                self.nameUnnamedPlaces()
                let image = UIImage(cgImage: art)
                self.progress = 1
                self.finishedArt = image
                let lineArt = await Self.lineArt(art)
                // The card is saved now: from here on it opens even if the wait is interrupted.
                try? await Task.sleep(for: .milliseconds(1100))
                // A newer photo may be developing now; only this one's own wait opens its card.
                guard !Task.isCancelled, case .developing = self.phase else { return }
                // The place may have been named while the picture was developing.
                let saved = self.store.cards.first(where: { $0.id == card.id }) ?? card
                withAnimation(Motion.reveal) {
                    self.phase = .postcard(PostcardDraft(card: saved, art: image, lineArt: lineArt))
                }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.creep?.cancel()
                self.failedAway = UIApplication.shared.applicationState == .background
                withAnimation(Motion.settle) { self.failedShot = shot }
                self.letGo()
            }
        }
    }

    /// Adds the default words and the subject to a saved card, each as soon as it is there. Whatever the person has
    /// done with the card meanwhile stays as it is.
    private func complete(_ id: Postcard.ID, size: CGSize, message: Task<String?, Never>, subject: Task<FocusPoint?, Never>,
                          faces: Task<[FaceBox], Never>) {
        Task { [weak self] in
            guard let text = await message.value, let self, !self.settled.contains(id),
                  var card = self.store.cards.first(where: { $0.id == id }),
                  card.message.isEmpty, card.messageSource == nil else { return }
            card.message = text
            card.messageSource = .auto
            withAnimation(Motion.settle) { self.update(card) }
        }
        Task { [weak self] in
            let found = await subject.value
            // What draws the eye is often not the person: the fronts must not cut a head off for it.
            guard let focus = Self.focus(found, keeping: await faces.value, size: size), let self,
                  var card = self.store.cards.first(where: { $0.id == id }) else { return }
            card.suggestedFocus = focus
            if card.focus == nil, !self.settled.contains(id) { card.focus = focus }
            withAnimation(Motion.settle) { self.update(card) }
        }
        Task { [weak self] in
            let found = await faces.value
            self?.keepFaces(found, of: id)
        }
    }

    /// Looks for the faces of a card made before the app kept them, in its picture.
    func findFaces(for card: Postcard, art: UIImage) async {
        guard card.faces == nil, let pixels = art.cgImage else { return }
        let look = faceFinder
        keepFaces(await Self.apart { look(pixels) }, of: card.id)
    }

    private func keepFaces(_ faces: [FaceBox], of id: Postcard.ID) {
        guard !settled.contains(id), var card = store.cards.first(where: { $0.id == id }), card.faces == nil else { return }
        card.faces = faces
        withAnimation(Motion.settle) { update(card) }
    }

    /// The person is sharing, saving or publishing this card as they see it now.
    func settle(_ card: Postcard) {
        settled.insert(card.id)
    }

    /// 取消, or 不要了 after a failure: the photo goes too.
    func cancelDeveloping() {
        if let shot { shots.remove(shot) }
        endDeveloping()
    }

    private func endDeveloping() {
        work?.cancel()
        work = nil
        creep?.cancel()
        shot = nil
        failedShot = nil
        letGo()
        withAnimation(Motion.settle) { phase = developOrigin }
    }

    /// Draws a photo again after a failure, or one left over from before the app was closed.
    func redraw(_ shot: PendingShot) {
        let shots = shots
        Task {
            let kept = await Task.detached(priority: .userInitiated) { (shots.photo(of: shot), shots.original(of: shot)) }.value
            guard let photo = kept.0 else {
                shots.remove(shot)
                waitingShots.removeAll { $0.id == shot.id }
                error = PhotoInput.InputError.unreadable.localizedDescription
                if failedShot == shot { endDeveloping() }
                return
            }
            draw(photo, shot: shot, original: kept.1, isNew: false)
        }
    }

    /// 存原图 for a photo that could not be drawn. True once it is in the photo library.
    func savePhoto(of shot: PendingShot) async -> Bool {
        let shots = shots
        do {
            guard let data = await Task.detached(priority: .userInitiated, operation: { shots.best(of: shot) }).value else {
                throw PhotoSaver.SaveError.failed
            }
            try await PhotoSaver.save(data: data)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func drop(_ shot: PendingShot) {
        shots.remove(shot)
        withAnimation(Motion.settle) { waitingShots.removeAll { $0.id == shot.id } }
    }

    /// Back on screen: a drawing that iOS stopped while the app was away starts again by itself.
    func resumeDrawing() {
        guard failedAway, let failedShot else { return }
        redraw(failedShot)
    }

    private func keepAlive() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Drawing") { [weak self] in
            MainActor.assumeIsolated { self?.letGo() }
        }
    }

    private func letGo() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// The last progress the renderer reported.
    private var reported = 0.0

    private func startCreeping() {
        creep?.cancel()
        creep = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, !Task.isCancelled else { return }
                // Slower and slower towards the next step, never past it.
                let ceiling = min(0.95, self.reported + 0.4)
                if self.progress < ceiling { self.progress += (ceiling - self.progress) * 0.02 }
            }
        }
    }

    /// Runs long work outside the few threads that async code shares: the models and Vision can take long to start,
    /// and must not hold a thread the drawing needs.
    private nonisolated static func apart<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: work()) }
        }
    }

    /// The middle of what draws the eye in a picture (Vision's attention saliency), or nil when nothing stands out.
    nonisolated static func subjectFocus(in image: CGImage) -> FocusPoint? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil,
              let objects = request.results?.first?.salientObjects, !objects.isEmpty else { return nil }
        let box = objects.map(\.boundingBox).reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else { return nil }
        // Vision counts y from the bottom.
        return FocusPoint(x: Double(box.midX), y: Double(1 - box.midY))
    }

    /// The faces in a picture (Vision). Someone whose face it misses, turned away or behind a hand, still has a head:
    /// the top of the upper body.
    nonisolated static func faces(in image: CGImage) -> [FaceBox] {
        let faces = PortraitPass.faces(in: image)
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = true
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([people])
        let bodies = (people.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox)
        return (faces + PostmarkPlacement.heads(of: bodies, without: faces)).map(FaceBox.init(vision:))
    }

    /// The subject of a card's picture, from what was found when it was made or looked for now.
    func suggestedFocus(for card: Postcard, art: UIImage) async -> FocusPoint {
        var found = card.suggestedFocus
        if found == nil, let pixels = art.cgImage {
            found = await Task.detached(priority: .userInitiated) { Self.subjectFocus(in: pixels) }.value
        }
        return Self.focus(found, keeping: card.faces ?? [], size: art.size) ?? .middle
    }

    /// The subject, moved where the fronts would otherwise cut a head off. Nil when nothing stands out and the middle
    /// shows everyone.
    nonisolated static func focus(_ subject: FocusPoint?, keeping faces: [FaceBox], size: CGSize) -> FocusPoint? {
        let start = (subject ?? .middle).point
        let kept = PictureFocus.keeping(faces.map(\.rect), from: start, image: size)
        return kept == start ? subject : FocusPoint(kept)
    }

    /// Whether "换一句" can write another default message.
    var canWriteMessages: Bool { messageWriter != nil }

    /// Another default message for a card: from its photo while that is still in memory, else from its picture.
    func anotherMessage(for card: Postcard, art: UIImage) async -> String? {
        guard let writer = messageWriter else { return nil }
        let source = sourcePhoto?.id == card.id ? sourcePhoto?.image : art.cgImage
        guard let source else { return nil }
        return await Task.detached(priority: .userInitiated) { writer.message(for: source) }.value
    }

    /// The picture and its line drawing, for sharing or saving a card from the album.
    func draft(for card: Postcard) async -> PostcardDraft? {
        guard let art = await store.loadArt(for: card) else {
            error = String(localized: "这张明信片的画面找不到了。")
            return nil
        }
        var lineArt: UIImage?
        if let pixels = art.cgImage { lineArt = await Self.lineArt(pixels) }
        return PostcardDraft(card: card, art: art, lineArt: lineArt)
    }

    /// Deletes a check-in for good. If it is the postcard on screen, goes back to the album.
    func delete(_ card: Postcard) {
        store.delete(card)
        leaveIfOpen([card])
    }

    /// Takes cards out of the album; `undoRemove` puts them back within five seconds. A card that is open on
    /// screen closes, going to `leavingTo` (the album unless told otherwise).
    func remove(_ cards: [Postcard], leavingTo destination: Phase = .home) {
        finishPendingUndo()
        let removed = store.remove(cards)
        guard !removed.cards.isEmpty else { return }
        leaveIfOpen(removed.cards, to: destination)
        let pending = PendingUndo(removed: removed)
        withAnimation(Motion.settle) { pendingUndo = pending }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.pendingUndo?.id == pending.id else { return }
            self.finishPendingUndo()
        }
    }

    func undoRemove() {
        guard let pending = pendingUndo else { return }
        withAnimation(Motion.settle) {
            store.restore(pending.removed)
            pendingUndo = nil
        }
    }

    private func finishPendingUndo() {
        guard let pending = pendingUndo else { return }
        store.purge(pending.removed)
        withAnimation(Motion.settle) { pendingUndo = nil }
    }

    private func leaveIfOpen(_ cards: [Postcard], to destination: Phase = .home) {
        if case .postcard(let draft) = phase, cards.contains(where: { $0.id == draft.card.id }) {
            withAnimation(Motion.settle) { phase = destination }
        }
    }

    /// Looks up street names for cards that have a position but no place yet. Needs the network: offline, the
    /// cards keep waiting and this runs again the next time the app comes back.
    func nameUnnamedPlaces() {
        guard !naming else {
            namingAgain = true
            return
        }
        naming = true
        Task { [weak self] in
            defer { self?.naming = false }
            guard let self else { return }
            repeat {
                self.namingAgain = false
                guard await self.namePass() else { return }
            } while self.namingAgain
        }
    }

    /// One pass over the cards waiting for a name. False when the geocoder can't be reached.
    private func namePass() async -> Bool {
        let waiting = store.cards.filter { $0.awaitsPlaceName && !unnamable.contains($0.id) }
        for card in waiting.prefix(30) {
            guard let point = card.location else { continue }
            let name: String
            switch await PlaceFinder.name(for: point) {
            case .found(let found): name = found
            case .nothingThere:
                // This spot has no usable name; the others may still have one.
                unnamable.insert(card.id)
                try? await Task.sleep(for: .milliseconds(1200))
                continue
            case .unreachable:
                return false // Offline or throttled: try again next launch or when the app comes back.
            }
            // The person may have named it meanwhile.
            guard var current = store.cards.first(where: { $0.id == card.id }), current.awaitsPlaceName else { continue }
            current.place = name
            current.placeSource = .auto
            current.placeDetailed = true
            update(current)
            try? await Task.sleep(for: .milliseconds(1200))
        }
        return true
    }

    /// Shows a problem; one that a switch in Settings solves comes with the button that opens them.
    func report(_ problem: Error) {
        errorNeedsSettings = (problem as? PhotoSaver.SaveError) == .denied || (problem as? LocationService.Problem) == .denied
        error = problem.localizedDescription
    }

    func goHome() {
        withAnimation(Motion.settle) { phase = .home }
    }

    /// Cards already offered to the Corner Map, so the offer comes once.
    var offeredMap: Set<UUID> = []
    /// Set by the camera's 打卡册 pile: the map opens the album as soon as it appears.
    @Published var albumRequested = false

    /// Back to the map with the 打卡册 open.
    func openAlbum() {
        albumRequested = true
        goHome()
    }

    func openCamera() {
        withAnimation(Motion.settle) { phase = .camera }
    }

    func backToCamera() {
        withAnimation(Motion.settle) { phase = .camera }
    }

    func update(_ card: Postcard) {
        if !store.update(card) { error = PostcardStore.StoreError.unwritable.localizedDescription }
        if case .postcard(var draft) = phase, draft.card.id == card.id {
            draft.card = card
            phase = .postcard(draft)
        }
    }

    func content(for card: Postcard, art: UIImage, lineArt: UIImage? = nil, showsCode: Bool = false) -> PostcardContent {
        PostcardContent(art: art, lineArt: lineArt, message: card.message, place: card.place, date: card.created,
                        serial: card.serial, signatureName: signature.name, signatureImage: signature.drawn,
                        showsSignature: card.showsSignature, showsDate: card.showsDate, showsCode: showsCode,
                        focus: (card.focus ?? .middle).point, faces: (card.faces ?? []).map(\.rect))
    }

    func content(for draft: PostcardDraft, showsCode: Bool = false) -> PostcardContent {
        PostcardContent(art: draft.art, lineArt: draft.lineArt, message: draft.card.message, place: draft.card.place,
                        date: draft.card.created, serial: draft.card.serial, signatureName: signature.name,
                        signatureImage: signature.drawn, showsSignature: draft.card.showsSignature,
                        showsDate: draft.card.showsDate, showsCode: showsCode,
                        focus: (draft.card.focus ?? .middle).point,
                        faces: (draft.card.faces ?? []).map(\.rect))
    }

    private func advance(_ value: Double) {
        guard case .developing = phase else { return }
        reported = max(reported, value)
        progress = max(progress, min(0.99, value))
    }

    /// The postmark's line drawing of a picture, drawn off the main thread.
    func lineArt(for art: CGImage) async -> UIImage? {
        await Self.lineArt(art)
    }

    private nonisolated static func lineArt(_ art: CGImage) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { PostmarkArt.lineArt(from: art) }.value
    }
}


/// Shows `AppModel.error` on the screen that is on top. An alert can't open from a screen that is under a cover, so
/// every cover carries this too, and only the one opened last answers.
struct ErrorAlert: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                model.errorScreens.removeAll { $0 == id }
                model.errorScreens.append(id)
            }
            .onDisappear { model.errorScreens.removeAll { $0 == id } }
            .alert(Text("出了点问题"), isPresented: Binding(get: { model.error != nil && model.errorScreens.last == id },
                                                       set: { if !$0 { model.error = nil } })) {
                if model.errorNeedsSettings {
                    Button("打开设置") {
                        model.error = nil
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    Button("以后再说", role: .cancel) { model.error = nil }
                } else {
                    Button("好") { model.error = nil }
                }
            } message: {
                Text(model.error ?? "")
            }
    }
}
