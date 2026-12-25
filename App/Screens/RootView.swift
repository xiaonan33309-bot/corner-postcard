import SwiftUI

struct RootView: View {
    @StateObject private var model: AppModel
    @StateObject private var updater: ModelUpdater
    @StateObject private var travellers: TravellerStore
    @StateObject private var map: SharedMapModel
    @StateObject private var images = MapImages()
    @Environment(\.scenePhase) private var scenePhase

    /// False in UI tests, which must not depend on the network or on a model release.
    private let checksForModels: Bool

    init(model: AppModel? = nil, checksForModels: Bool = true, travellers: TravellerStore? = nil,
         map: SharedMapModel? = nil, updater: ModelUpdater? = nil) {
        _updater = StateObject(wrappedValue: updater ?? ModelUpdater())
        _model = StateObject(wrappedValue: model ?? AppModel())
        _travellers = StateObject(wrappedValue: travellers ?? TravellerStore())
        _map = StateObject(wrappedValue: map ?? SharedMapModel(service: SharedMap.makeService()))
        self.checksForModels = checksForModels
    }

    var body: some View {
        ZStack {
            // Paper everywhere; the camera is plain black like the system camera's, and the drawing screen fills
            // itself with the picture.
            if model.phase == .camera || isDeveloping {
                Color.black.ignoresSafeArea()
            } else {
                Quiet.mist.ignoresSafeArea()
            }
            if travellers.traveller == nil {
                WelcomeScreen()
                    .transition(.fade)
            } else {
                screen
            }
        }
        .animation(Motion.reveal, value: travellers.traveller == nil)
        .overlay(alignment: .bottom) {
            // On the map the album and viewer covers show their own undo bar.
            if model.phase != .home, let pending = model.pendingUndo {
                UndoBar(count: pending.removed.cards.count) { model.undoRemove() }
                    .padding(.bottom, 128)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(verbatim: Trace.shared.text).font(.system(size: 1)).opacity(0.02).accessibilityIdentifier("trace")
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            // Offered on the map only, never over the camera or a postcard being made.
            if model.phase == .home, travellers.traveller != nil {
                if let shot = model.waitingShots.first {
                    WaitingShotCard(shot: shot)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if updater.needsAnswer {
                    ModelUpdateCard(updater: updater)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .overlay(alignment: .top) {
            if !isOccupied, travellers.traveller != nil, let notice = updater.notice {
                UpdateBanner(notice: notice) { withAnimation(Motion.settle) { updater.closeNotice() } }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.settle, value: updater.notice)
        .animation(Motion.settle, value: model.waitingShots)
        .animation(Motion.settle, value: updater.state)
        .task {
            model.nameUnnamedPlaces()
            updater.isBusy = { [weak model] in model?.isOccupied ?? false }
            if checksForModels { updater.resumeUnfinished(); updater.check() }
            await DiagnosticReport.sendWaiting()
        }
        .task(id: travellers.traveller?.code) { await meetTheMap() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in images.releaseLarge() }
        .onReceive(NotificationCenter.default.publisher(for: .modelsDidChange)) { _ in model.reloadModels() }
        .environmentObject(model)
        .environmentObject(model.store)
        .environmentObject(model.signature)
        .environmentObject(travellers)
        .environmentObject(map)
        .environmentObject(images)
        .environmentObject(updater)
        .tint(Quiet.dusk)
        .preferredColorScheme(model.phase == .camera || isDeveloping ? .dark : .light)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            model.resumeDrawing()
            model.nameUnnamedPlaces()
            if checksForModels { updater.resumeUnfinished(); updater.check() }
        }
        .modifier(ErrorAlert())
        .environmentObject(model)
    }

    /// What the map's server should know or tell at every launch, retried until it works: the traveller's number, the
    /// postcards they still have up (after a reinstall this phone has no list of them), and a changed nickname.
    private func meetTheMap() async {
        images.refetch = { [service = map.service] id in try? await service.postcard(id) }
        guard let traveller = travellers.traveller else { return }
        if !travellers.isRegistered, await map.service.register(traveller) { travellers.isRegistered = true }
        await map.recoverPublished()
        await map.rename(to: traveller.nickname)
    }

    private var isOccupied: Bool { model.isOccupied }

    private var isDeveloping: Bool {
        if case .developing = model.phase { return true }
        return false
    }

    @ViewBuilder private var screen: some View {
        ZStack {
            switch model.phase {
            case .home:
                MapHomeScreen(location: model.location)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 30)), removal: .opacity.combined(with: .letsTouchesThrough)))
            case .camera:
                CameraScreen()
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.04)),
                                            removal: .opacity.combined(with: .letsTouchesThrough)))
            case .developing(let photo):
                DevelopScreen(photo: photo)
                    .transition(.fade)
            case .postcard(let draft):
                PostcardScreen(draft: draft)
                    .id(draft.id)
                    // No slide for the whole page: its buttons can be tapped where they are from the first moment. The
                    // postcard and the panels below rise by themselves.
                    .transition(.fade)
            }
        }
    }
}

/// A photo whose drawing never finished, because the app was closed or the phone ran out of battery: draw it now,
/// keep the photo, or let it go.
struct WaitingShotCard: View {
    let shot: PendingShot
    @EnvironmentObject private var model: AppModel
    @State private var saving = false
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                QuietGlyph(systemImage: "photo.badge.arrow.down", size: 16, plate: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("有一张照片还没画完").font(Quiet.body(16, weight: .medium)).foregroundStyle(Quiet.ink)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(verbatim: PostcardFormat.dotted(shot.created) + " · " + PostcardFormat.clock(shot.created))
                        .font(Quiet.mono(11.5)).foregroundStyle(Quiet.secondary)
                }
                Spacer(minLength: 0)
                RoundIconButton(systemImage: "trash", size: 34, label: "不要了") { dropping = true }
                    .accessibilityIdentifier("shot-drop")
            }
            HStack(spacing: 10) {
                GhostButton(title: "存原图") {
                    saving = true
                    Task {
                        if await model.savePhoto(of: shot) { model.drop(shot) }
                        saving = false
                    }
                }
                .accessibilityIdentifier("shot-save")
                DuskButton(title: "接着画", systemImage: "paintbrush.pointed") { model.redraw(shot) }
                    .accessibilityIdentifier("shot-continue")
            }
            .disabled(saving)
        }
        .padding(16)
        .quietCard(radius: 22)
        .padding(.horizontal, 16)
        .confirmationDialog(Text("删除这张照片？"), isPresented: $dropping, titleVisibility: .visible) {
            Button("删除", role: .destructive) { model.drop(shot) }
        } message: {
            Text("它还没有存到相册，删除后找不回来。")
        }
    }
}
