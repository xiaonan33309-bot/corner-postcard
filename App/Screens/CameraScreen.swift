import PhotosUI
import SwiftUI
import UIKit

struct CameraScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    @StateObject private var camera = CameraController()
    @StateObject private var coach = ShotCoachSession()
    @State private var pickedItem: PhotosPickerItem?
    @State private var flash = false
    @State private var shot = 0
    @State private var capturing = false
    /// Where the person tapped to focus (0...1 of the viewfinder), shown with the brightness control for a few seconds.
    @State private var tapFocus: CGPoint?
    @State private var tapBias: Double = 0
    @State private var biasAtDragStart: Double?
    @State private var focusTouch = 0
    @State private var zoomAtPinchStart: Double?
    /// Without a camera (the simulator), AI 构图 reads the sample street over and over, as if it were live.
    @State private var sampleFeed: Task<Void, Never>?
    /// Held down on the viewfinder: show the whole camera frame, as it was before AI 构图 framed it.
    @GestureState private var showingOriginal = false
    /// The picture before AI 构图's changes: while the viewfinder is held, or for a moment after each adjustment.
    private var seeingOriginal: Bool { showingOriginal || coach.revealing }
    /// The setting under the picture the person tapped, shown with its value (and a dial for exposure).
    @State private var chosenParam: Param?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        GeometryReader { proxy in
            // Like the system camera: the controls in a bar above the picture, the picture as wide as the screen,
            // and AI 构图's words and instruments in the panel below it. Nothing is drawn on the picture. On short
            // screens the picture gives way to the shutter.
            let room = proxy.size.height - Self.headerHeight - Self.paramsHeight - Self.stripHeight - Self.controlsHeight
                - 4 * Self.gap
            let width = min(proxy.size.width, max(200, room) * 3 / 4)
            VStack(spacing: Self.gap) {
                header.frame(height: Self.headerHeight)
                    .padding(.horizontal, 14)
                // The settings sit above the picture and light up one by one while AI adjusts them; the dial for
                // the current one turns under the picture.
                paramRow.frame(height: Self.paramsHeight)
                viewfinder.frame(width: width, height: width * 4 / 3)
                Group {
                    if coachShowing && !seeingOriginal && !coach.steps.isEmpty {
                        AdjustPanel(session: coach)
                    } else if let chosen = chosenParam {
                        paramDetail(chosen)
                    } else {
                        CoachLine(session: coach, idleHint: hint, active: coachAvailable, original: coachShowing && seeingOriginal)
                    }
                }
                .frame(height: Self.stripHeight, alignment: .top)
                Spacer(minLength: 0)
                controls.padding(.horizontal, 22)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(.bottom, 6)
        .background(Color.black.ignoresSafeArea())
        .overlay { if flash { Color.white.ignoresSafeArea().allowsHitTesting(false) } }
        .sensoryFeedback(.impact(weight: .medium), trigger: shot)
        .sensoryFeedback(.success, trigger: coach.lockedCount)
        .task {
            // No permission prompt over the viewfinder: it is asked for after the first shot.
            model.location.start(for: .camera, askIfNeeded: false)
            connectCoach()
            await camera.start()
        }
        .onDisappear {
            sampleFeed?.cancel()
            camera.readFrames(every: 0, handler: nil)
            camera.stop()
            model.location.stop(for: .camera)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await camera.start() }
            } else if phase == .background {
                // Pulling down the notifications only covers the camera for a moment: it stays on.
                camera.stop()
            }
        }
        .onChange(of: camera.focusReleases) { _, _ in
            guard !coachShowing else { return }
            withAnimation(Motion.settle) {
                tapFocus = nil
                tapBias = 0
            }
        }
        .modifier(PhotoImport(item: $pickedItem))
        .modifier(SwipeBack { model.goHome() })
        .onChange(of: camera.state) { _, _ in readFrames() }
        .onChange(of: camera.position) { _, _ in readFrames() }
        .onChange(of: coach.isOn) { _, _ in readFrames() }
    }

    static let headerHeight: CGFloat = 44
    static let paramsHeight: CGFloat = 56
    static let stripHeight: CGFloat = 64
    static let controlsHeight: CGFloat = 112
    static let gap: CGFloat = 8

    /// AI 构图 reads the back camera, or the sample street when there is no camera.
    private var coachAvailable: Bool {
        (camera.state == .running && camera.position == .back) || camera.state == .unavailable
    }

    /// AI 构图 is on and has something to read.
    private var coachShowing: Bool { coach.isOn && coachAvailable }

    /// The part of the camera frame the viewfinder shows: AI 构图's framing, or all of it.
    private var finderFraming: Framing {
        coachShowing && !seeingOriginal && !camera.isLandscape ? coach.shownFraming : .identity
    }

    /// The bar above the picture, like the system camera's: close and flash on the left, the AI 构图 switch in the middle,
    /// the front and back camera switch on the right.
    private var header: some View {
        ZStack {
            HStack(spacing: 10) {
                // Back to the map: the camera is a screen of its own, so it needs its own way out.
                Button { model.goHome() } label: {
                    Label { Text("地图").lineLimit(1) } icon: {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .medium))
                    }
                    .labelStyle(.titleAndIcon)
                    .font(Quiet.body(15))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(.white.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(Text("回到地图"))
                .accessibilityIdentifier("camera-close")
                if camera.hasFlash && camera.state == .running {
                    Button {
                        camera.flash = camera.flash.next
                    } label: {
                        Image(systemName: flashIcon)
                            .font(.system(size: 16))
                            .foregroundStyle(camera.flash == .off ? .white : CameraInk.yellow)
                            .frame(width: 38, height: 38)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(PressableStyle())
                    .sensoryFeedback(.selection, trigger: camera.flash)
                    .accessibilityLabel(flashLabel)
                    .accessibilityIdentifier("flash")
                }
                Spacer()
                if camera.canSwitchCamera && camera.state == .running {
                    Button {
                        tapFocus = nil
                        Task { await camera.switchCamera() }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("切换前后摄像头"))
                    .accessibilityIdentifier("switch-camera")
                }
            }
            if coachAvailable {
                AISwitch(isOn: coach.isOn, working: coach.state == .reading || coach.state == .framing) {
                    coach.setEnabled(!coach.isOn)
                }
            }
        }
    }

    private var flashIcon: String {
        switch camera.flash {
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        case .off: return "bolt.slash.fill"
        }
    }

    private var flashLabel: Text {
        switch camera.flash {
        case .auto: return Text("闪光灯自动")
        case .on: return Text("闪光灯开")
        case .off: return Text("闪光灯关")
        }
    }

    // MARK: The settings under the picture

    enum Param: Equatable { case zoom, level, focus, exposure, warmth, colour }

    /// Which setting AI 构图 is adjusting at this step.
    private func adjusting(_ param: Param) -> Bool {
        guard coachShowing, let step = coach.step else { return false }
        switch (param, step) {
        case (.level, .level), (.zoom, .frame), (.focus, .focus), (.exposure, .exposure): return true
        case (.colour, .colour): return true
        case let (.warmth, .colour(notes)): return notes.contains { $0.kind == .whiteBalance }
        default: return false
        }
    }

    private func aiNote(_ kind: CameraNote.Kind) -> CameraNote? {
        coachShowing ? coach.appliedNotes.first { $0.kind == kind } : nil
    }

    /// The camera's settings in a row under the picture, like the system camera's controls. Each one lights up
    /// and its value moves while AI 构图 sets it; a tap shows it (and, for the lens and exposure, changes it).
    private var paramRow: some View {
        let lens = camera.zoom
        let framed = coachShowing ? coach.framing.zoom : 1
        let level = coachShowing ? coach.change.levelled : nil
        let exposure = aiNote(.exposure)?.value ?? (coachShowing ? 0 : tapBias)
        let warmth = aiNote(.whiteBalance)
        let colour = aiNote(.colour)
        let focus = aiNote(.focus)
        return HStack(spacing: 0) {
            ParamButton(title: String(localized: "变焦"), systemImage: nil, value: lens * framed,
                        format: { $0.formatted(.number.precision(.fractionLength(1))) + "×" },
                        adjusting: adjusting(.zoom), setByAI: framed > 1.01, selected: chosenParam == .zoom) {
                nextLens()
            }
            .accessibilityIdentifier("param-zoom")
            Spacer(minLength: 0)
            ParamButton(title: String(localized: "拉正"), systemImage: "level", value: level ?? 0,
                        format: { $0.formatted(.number.precision(.fractionLength(1))) + "°" },
                        adjusting: adjusting(.level), setByAI: level != nil, selected: chosenParam == .level) { choose(.level) }
            Spacer(minLength: 0)
            ParamButton(title: String(localized: "对焦"), systemImage: "scope",
                        text: focus == nil ? "AF" : "AF·",
                        adjusting: adjusting(.focus), setByAI: focus != nil, selected: chosenParam == .focus) { choose(.focus) }
            Spacer(minLength: 0)
            ParamButton(title: String(localized: "曝光"), systemImage: "plusminus.circle", value: exposure,
                        format: RulerDial.ev,
                        adjusting: adjusting(.exposure), setByAI: aiNote(.exposure) != nil,
                        selected: chosenParam == .exposure) { choose(.exposure) }
                .accessibilityIdentifier("param-exposure")
            Spacer(minLength: 0)
            ParamButton(title: String(localized: "色温"), systemImage: "thermometer.sun",
                        text: warmth.map { "\(Int($0.value))K" } ?? "AWB",
                        adjusting: adjusting(.warmth), setByAI: warmth != nil, selected: chosenParam == .warmth) { choose(.warmth) }
            Spacer(minLength: 0)
            ParamButton(title: String(localized: "色彩"), systemImage: "camera.filters", value: (colour?.value ?? 0) * 100,
                        format: { $0 < 0.5 ? "0" : "+" + Int($0.rounded()).formatted() },
                        adjusting: adjusting(.colour), setByAI: colour != nil, selected: chosenParam == .colour) { choose(.colour) }
        }
        .padding(.horizontal, 14)
        .animation(Motion.settle, value: coach.step)
    }

    private func choose(_ param: Param) {
        withAnimation(Motion.settle) { chosenParam = chosenParam == param ? nil : param }
    }

    /// The lens button steps through the lenses, like the system camera's 0.5× / 1× / 2×.
    private func nextLens() {
        let stops = camera.zoomStops
        guard stops.count > 1 else { return }
        // The next lens up from where a pinch may have left the zoom, then round to the widest.
        let next = stops.first { $0.label > camera.zoom + 0.01 } ?? stops[0]
        withAnimation(Motion.settle) { camera.setZoom(next) }
    }

    /// What a tapped setting is at, and why; exposure gets a dial to drag.
    @ViewBuilder private func paramDetail(_ param: Param) -> some View {
        HStack(spacing: 10) {
            switch param {
            case .exposure:
                ExposureDragDial(value: coachShowing ? (aiNote(.exposure)?.value ?? 0) : tapBias) { bias in
                    tapBias = bias
                    camera.setExposureBias(Float(bias))
                }
            default:
                Text(paramText(param))
                    .font(Typeface.kaiScaled(14, relativeTo: .callout))
                    .lineLimit(2).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { choose(param) } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(Text("关闭"))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .accessibilityIdentifier("param-detail")
    }

    private func paramText(_ param: Param) -> String {
        let note: CameraNote?
        switch param {
        case .level:
            if let level = coachShowing ? coach.change.levelled : nil {
                return String(localized: "画面歪了 \(level.oneDecimal)°，AI 已自动拉正")
            }
            return String(localized: "画面是平的，不用拉正")
        case .focus: note = aiNote(.focus)
        case .warmth: note = aiNote(.whiteBalance)
        case .colour: note = aiNote(.colour) ?? aiNote(.contrast)
        case .zoom, .exposure: note = nil
        }
        if let note { return [note.valueText, note.reasonText].compactMap { $0 }.joined(separator: " · ") }
        return coachShowing ? String(localized: "AI 认为不用调，保持相机自动") : String(localized: "相机自动；打开 AI 构图后由 AI 调好")
    }

    private var hint: LocalizedStringKey {
        if camera.state == .denied { return "拍下街角，画成一张动画里的明信片" }
        if camera.state == .unavailable { return "这台设备没有可用的相机，按拍照会用这张示例街景" }
        if camera.isLandscape { return "横着拍，明信片能用上整张画面" }
        return camera.state == .running ? "点按画面对焦，上下拖动调亮度。横拿手机拍，明信片画面更完整"
            : "横拿手机拍，明信片画面更完整"
    }

    /// Tap to focus and meter there; drag up or down to make the picture brighter or darker.
    private func tapToFocus(at location: CGPoint, in size: CGSize) {
        guard camera.state == .running || coachShowing, size.width > 0, size.height > 0 else { return }
        let point = CGPoint(x: min(1, max(0, location.x / size.width)), y: min(1, max(0, location.y / size.height)))
        // While AI 构图 frames, a tap says what to shoot, and focuses there too.
        if coachShowing {
            coach.pick(point)
            if camera.state == .running { camera.focus(at: coach.framing.framePoint(fromView: point)) }
            return
        }
        withAnimation(Motion.settle) {
            tapFocus = point
            tapBias = 0
        }
        camera.focus(at: point)
        holdFocusMark()
    }

    private func holdFocusMark() {
        focusTouch += 1
        let touch = focusTouch
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard touch == focusTouch else { return }
            withAnimation(Motion.settle) { tapFocus = nil }
        }
    }

    private var viewfinder: some View {
        ZStack {
            // AI 构图's framing: the viewfinder shows exactly the part of the frame the photo will keep.
            finderContent
                .liveLook(coachShowing && !seeingOriginal ? coach.liveLook : .none)
                .modifier(FramingEffect(framing: finderFraming))
                .animation(.easeInOut(duration: 0.35), value: seeingOriginal)
            if let tapFocus, !coachShowing {
                GeometryReader { proxy in
                    FocusMark(active: true, exposure: tapBias == 0 ? 0.0001 : tapBias)
                        .position(x: tapFocus.x * proxy.size.width, y: tapFocus.y * proxy.size.height)
                }
                .allowsHitTesting(false)
                .transition(.scale(scale: 1.4).combined(with: .opacity))
            }
            // Taps and vertical drags for focus and brightness, under the buttons drawn on the viewfinder.
            GeometryReader { proxy in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in tapToFocus(at: location, in: proxy.size) }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.3)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .updating($showingOriginal) { value, state, _ in
                                if case .second(true, _) = value, coachShowing { state = true }
                            }
                    )
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                guard tapFocus != nil, abs(value.translation.height) > abs(value.translation.width) else { return }
                                let start = biasAtDragStart ?? tapBias
                                biasAtDragStart = start
                                tapBias = min(2, max(-2, start - Double(value.translation.height) / 90))
                                camera.setExposureBias(Float(tapBias))
                                holdFocusMark()
                            }
                            .onEnded { _ in biasAtDragStart = nil }
                    )
                    .simultaneousGesture(
                        MagnifyGesture(minimumScaleDelta: 0.02)
                            .onChanged { value in
                                let start = zoomAtPinchStart ?? camera.zoom
                                zoomAtPinchStart = start
                                camera.setZoom(to: start * value.magnification)
                            }
                            .onEnded { _ in zoomAtPinchStart = nil }
                    )
            }
            .allowsHitTesting(camera.state == .running || (camera.state == .unavailable && coachShowing))
        }
        .clipped()
        .contentShape(Rectangle())
        .scaleEffect(capturing ? 0.97 : 1)
        .animation(Motion.press, value: capturing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("取景框"))
    }

    /// Hooks AI 构图 to the camera and starts it watching, as on every visit to the camera.
    private func connectCoach() {
        let camera = self.camera
        coach.applyCamera = { plan in await camera.apply(plan) }
        coach.resetCamera = { await camera.resetAdjustments() }
        coach.restart()
    }

    /// AI 构图 reads the frame slowly while it only watches, often while it guides, and not at all when off.
    private func readFrames() {
        let coach = self.coach
        if camera.state == .unavailable {
            feedSample()
            return
        }
        guard camera.state == .running, camera.position == .back, coach.isOn else {
            camera.readFrames(every: 0, handler: nil)
            return
        }
        camera.readFrames(every: 0.16) { reading in
            Task { @MainActor in coach.receive(reading) }
        }
    }

    /// Without a camera (the simulator), AI 构图 works on the sample street.
    private func feedSample() {
        guard sampleFeed == nil else { return }
        let coach = self.coach
        sampleFeed = Task {
            let reading: SceneReading? = await Task.detached(priority: .userInitiated) {
                guard let image = UIImage(named: "SceneArtwork"), let cgImage = try? PhotoInput.uprightImage(from: image) else { return nil }
                var reading = SceneReader().read(cgImage)
                reading.roll = 0
                return reading
            }.value
            guard let reading else { return }
            while !Task.isCancelled {
                coach.receive(reading)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    @ViewBuilder private var finderContent: some View {
        switch camera.state {
        case .running:
            CameraPreview(session: camera.session, position: camera.position) {
                if !capturing { Task { await shoot() } }
            }
        case .denied:
            placeholder(text: "需要相机权限才能拍照。也可以从相册选一张。", action: ("打开设置", {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }))
        case .interrupted:
            placeholder(text: "相机正被电话或别的 App 使用，空出来后会自动恢复。")
        case .unavailable:
            Color.clear.overlay(Image("SceneArtwork").resizable().scaledToFill()).clipped()
        case .idle:
            Color.black.opacity(0.25)
        }
    }

    private func placeholder(text: LocalizedStringKey, action: (LocalizedStringKey, () -> Void)? = nil) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill").font(.system(size: 30))
            Text(text).font(Typeface.kaiScaled(15)).multilineTextAlignment(.center)
            if let action {
                Button(action: action.1) {
                    Text(action.0).font(Typeface.kaiScaled(15)).padding(.horizontal, 18).padding(.vertical, 9)
                        .background(.white.opacity(0.2), in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.35))
    }

    private var controls: some View {
        HStack(alignment: .top) {
            PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                BlankPrintLabel()
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(Text("从相册选"))
            .accessibilityIdentifier("import")
            Spacer()
            ShutterButton(enabled: !capturing && (camera.state == .running || camera.state == .unavailable)) { Task { await shoot() } }
            Spacer()
            PostcardPileButton { model.openAlbum() }
                .accessibilityIdentifier("album")
        }
    }

    private func shoot() async {
        capturing = true
        shot += 1
        model.location.start(for: .camera)
        withAnimation(.easeOut(duration: 0.05)) { flash = true }
        withAnimation(.easeIn(duration: 0.45).delay(0.06)) { flash = false }
        defer { capturing = false }
        let look = coachShowing ? coach.appliedLook : nil
        // The photo keeps what the viewfinder shows; it is decoded larger first so the crop stays sharp.
        var framing = coachShowing && !camera.isLandscape ? coach.shownFraming : .identity
        // Level to the phone's tilt at this very moment: the viewfinder trails it by a reading or two.
        if !framing.isIdentity, let roll = camera.currentRoll() {
            framing = framing.levelled(AutoFramer.levelAngle(roll: roll))
        }
        let longEdge = framing.isIdentity ? PhotoInput.longEdge : FramingRenderer.sourceLongEdge(for: framing, output: PhotoInput.longEdge)
        do {
            var photo: CGImage
            // The camera's own file is kept with the card, so the untouched photo can be saved too.
            var original: Data?
            if camera.state == .running {
                let data = try await camera.capture()
                original = data
                photo = try await PhotoInput.decoded(data, longEdge: longEdge)
            } else if camera.state == .unavailable, let sample = UIImage(named: "SceneArtwork") {
                photo = try PhotoInput.uprightImage(from: sample, longEdge: longEdge)
                original = sample.jpegData(compressionQuality: 0.92)
            } else {
                return
            }
            // AI 构图's framing, then its contrast and colour; the camera's own file stays untouched as the original.
            if !framing.isIdentity {
                let whole = photo
                if let framed = await Task.detached(priority: .userInitiated, operation: { FramingRenderer.crop(whole, to: framing) }).value {
                    photo = framed
                }
            }
            if let look, !look.isNone {
                let plain = photo
                if let toned = await Task.detached(priority: .userInitiated, operation: { ToneRenderer.apply(look, to: plain) }).value {
                    photo = toned
                }
            }
            model.develop(photo, original: original, look: look, at: camera.state == .running ? model.location.current : LocationService.testPoint)
        } catch {
            model.report(error)
        }
    }
}
