import AVFoundation
import AVKit
import CoreImage
import CoreMotion
import SwiftUI
import UIKit

/// The camera for one still photo: the back lenses (0.5x, 1x, 2x where the iPhone has them) or the front camera.
/// Everything stays on this iPhone.
final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate,
    AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum State: Equatable {
        case idle, running, denied, unavailable
        /// A call or another app has the camera; it comes back by itself.
        case interrupted
    }

    enum CaptureError: LocalizedError {
        case notRunning, failed

        var errorDescription: String? { String(localized: "没拍成，请再按一次拍照。") }
    }

    /// One of the zoom buttons: the label people know (0.5, 1, 2) and the device zoom factor behind it.
    struct ZoomStop: Equatable, Identifiable {
        let label: Double
        let factor: CGFloat
        var id: Double { label }
    }

    enum Flash: Equatable, CaseIterable {
        case auto, on, off

        var next: Flash {
            switch self {
            case .auto: return .on
            case .on: return .off
            case .off: return .auto
            }
        }

        fileprivate var mode: AVCaptureDevice.FlashMode {
            switch self {
            case .auto: return .auto
            case .on: return .on
            case .off: return .off
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var zoomStops: [ZoomStop] = []
    @Published private(set) var zoom: Double = 1
    @Published private(set) var hasFlash = false
    @Published var flash: Flash = .auto
    @Published private(set) var canSwitchCamera = false
    /// The iPhone is held sideways, so the photo comes out landscape.
    @Published private(set) var isLandscape = false
    /// Counts how often the picture changed so much that a spot the person had focused on was let go.
    @Published private(set) var focusReleases = 0
    private var observers: [NSObjectProtocol] = []
    /// The device zoom factor that is 1x on screen, and how far the pinch goes on each side.
    private var mainFactor: CGFloat = 1
    static let longestZoom = 5.0
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    /// Viewfinder frames, read by AI 构图 at the pace it asks for.
    private let frames = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "dev.streetroam.camera")
    private let frameQueue = DispatchQueue(label: "dev.streetroam.camera.frames")
    private let reader = SceneReader()
    /// How the phone is held, for AI 构图's level and angle.
    private let motion = CMMotionManager()
    private var device: AVCaptureDevice?
    private var input: AVCaptureDeviceInput?
    /// Seconds between frames AI 构图 reads, 0 for none; touched only on `frameQueue`.
    private var readingInterval: TimeInterval = 0
    private var lastReading: CFAbsoluteTime = 0
    /// Gets each reading, on the frame queue.
    private var readingHandler: (@Sendable (SceneReading) -> Void)?
    private var configured = false
    /// The screen is open, so the session should run; touched only on `queue`.
    private var wanted = false
    private var pending: CheckedContinuation<Data, Error>?
    /// Keeps photos level however the iPhone is held, although the screens stay portrait.
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?

    func start() async {
        #if targetEnvironment(simulator)
        await publish(.unavailable)
        return
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { await publish(.denied); return }
        default:
            await publish(.denied)
            return
        }
        // The camera screen may have closed while the permission prompt was up: then stay off.
        guard !Task.isCancelled else { return }
        let running: Bool = await withCheckedContinuation { done in
            queue.async {
                self.wanted = true
                if !self.configured { self.configured = self.configure() }
                if self.configured, !self.session.isRunning { self.session.startRunning() }
                done.resume(returning: self.configured)
            }
        }
        if running, motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 1.0 / 20
            motion.startDeviceMotionUpdates()
        }
        await publish(running ? .running : .unavailable)
        #endif
    }

    func stop() {
        queue.async {
            self.wanted = false
            if self.session.isRunning { self.session.stopRunning() }
        }
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
    }

    /// Returns the photo as encoded HEIF or JPEG data, with its orientation in the metadata.
    func capture() async throws -> Data {
        guard state == .running else { throw CaptureError.notRunning }
        let flash = flash
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.pending == nil else { continuation.resume(throwing: CaptureError.failed); return }
                self.pending = continuation
                let settings = AVCapturePhotoSettings()
                settings.photoQualityPrioritization = .balanced
                let wanted = flash.mode
                if self.output.supportedFlashModes.contains(wanted) { settings.flashMode = wanted }
                let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
                if let connection = self.output.connection(with: .video) {
                    if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                    // The front camera's photo matches what the viewfinder showed, like a mirror.
                    if connection.isVideoMirroringSupported {
                        connection.automaticallyAdjustsVideoMirroring = false
                        connection.isVideoMirrored = self.device?.position == .front
                    }
                }
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    /// Switches between the back and the front camera.
    func switchCamera() async {
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        let switched: AVCaptureDevice? = await withCheckedContinuation { done in
            queue.async {
                guard let device = Self.camera(at: next), let input = try? AVCaptureDeviceInput(device: device) else {
                    done.resume(returning: nil)
                    return
                }
                self.session.beginConfiguration()
                if let old = self.input { self.session.removeInput(old) }
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.input = input
                    self.device = device
                } else if let old = self.input {
                    self.session.addInput(old)
                }
                self.session.commitConfiguration()
                guard self.device === device else { done.resume(returning: nil); return }
                Self.startOnMainLens(device)
                self.watchRotation(of: device)
                done.resume(returning: device)
            }
        }
        guard let switched else { return }
        await publishDevice(switched)
    }

    /// Zooms to one of `zoomStops`, easing there like the system camera.
    func setZoom(_ stop: ZoomStop) {
        zoom = stop.label
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let factor = min(max(stop.factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            device.ramp(toVideoZoomFactor: factor, withRate: 6)
        }
    }

    /// The widest picture this camera takes: 0.5 with an ultra wide lens, otherwise 1.
    var widestZoom: Double { zoomStops.first?.label ?? 1 }

    /// Follows a pinch on the viewfinder.
    func setZoom(to label: Double) {
        let wanted = min(Self.longestZoom, max(widestZoom, label))
        guard abs(wanted - zoom) > 0.005 else { return }
        zoom = wanted
        let main = mainFactor
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            device.videoZoomFactor = min(max(CGFloat(wanted) * main, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        }
    }

    /// The scene changed: the spot the person tapped is no longer what they are looking at, so the camera focuses by
    /// itself again, like the system camera.
    private func releaseFocus() {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let middle = CGPoint(x: 0.5, y: 0.5)
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = middle
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = middle
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(0, completionHandler: nil)
            device.isSubjectAreaChangeMonitoringEnabled = false
            Task { @MainActor in self.focusReleases += 1 }
        }
    }

    /// A phone call, another app or a system fault can take the camera away while the screen is open.
    private func watchSession() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
                let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                // Leaving the app interrupts it too, and nobody sees that.
                guard raw != AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue else { return }
                Task { @MainActor in self?.publish(.interrupted) }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor in if self?.state == .interrupted { self?.publish(.running) } }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    self.pending?.resume(throwing: CaptureError.failed)
                    self.pending = nil
                    if self.wanted, !self.session.isRunning { self.session.startRunning() }
                }
            },
            center.addObserver(forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
                self?.releaseFocus()
            },
        ]
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Focuses and meters at a point of the upright viewfinder (0...1 on both axes).
    func focus(at point: CGPoint) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let devicePoint = Self.devicePoint(point, front: device.position == .front)
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.autoExpose) {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .autoExpose
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
            device.setExposureTargetBias(0, completionHandler: nil)
        }
    }

    /// Brighter or darker, in EV, after a tap to focus.
    func setExposureBias(_ bias: Float) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            device.setExposureTargetBias(min(device.maxExposureTargetBias, max(device.minExposureTargetBias, bias)),
                                         completionHandler: nil)
        }
    }

    /// Reads viewfinder frames for AI 构图 every `interval` seconds (0 stops), handing each reading to `handler`
    /// on the frame queue.
    func readFrames(every interval: TimeInterval, handler: (@Sendable (SceneReading) -> Void)?) {
        frameQueue.async {
            self.readingInterval = interval
            self.readingHandler = handler
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard readingInterval > 0, let handler = readingHandler, now - lastReading >= readingInterval else { return }
        // AI 构图 reads the picture upright for a phone held upright; held sideways it waits.
        var roll: Double?
        if let gravity = motion.deviceMotion?.gravity {
            guard abs(gravity.y) >= abs(gravity.x) else { return }
            roll = Self.roll(gravity)
        }
        lastReading = now
        var reading = reader.read(buffer, orientation: .right)
        reading.roll = roll
        handler(reading)
    }

    /// How far the phone is turned clockwise from upright, in degrees, now. Nil without motion data or held
    /// sideways.
    func currentRoll() -> Double? {
        guard let gravity = motion.deviceMotion?.gravity, abs(gravity.y) >= abs(gravity.x) else { return nil }
        return Self.roll(gravity)
    }

    /// The phone's turn from gravity. Pointing nearly straight up or down (food, a ceiling), the turn is not
    /// measurable and there is no up in the picture: 0, so nothing is levelled.
    static func roll(_ gravity: CMAcceleration) -> Double {
        guard (gravity.x * gravity.x + gravity.y * gravity.y).squareRoot() >= 0.5 else { return 0 }
        return atan2(gravity.x, -gravity.y) * 180 / .pi
    }

    /// Applies AI 构图's camera settings. Exposure eases over about half a second so the change is seen
    /// happening. Points are in upright viewfinder coordinates.
    func apply(_ settings: CameraPlan) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { done.resume() }
                guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
                defer { device.unlockForConfiguration() }
                // AI 构图 sets focus, then exposure, then colour, one call each: a point already set is left
                // alone, so the lens does not hunt again.
                if let point = settings.focusPoint, device.isFocusPointOfInterestSupported,
                   device.isFocusModeSupported(.continuousAutoFocus) {
                    let wanted = Self.devicePoint(point)
                    if !Self.near(device.focusPointOfInterest, wanted) || device.focusMode != .continuousAutoFocus {
                        device.focusPointOfInterest = wanted
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if let point = settings.exposurePoint ?? settings.focusPoint, device.isExposurePointOfInterestSupported,
                   device.isExposureModeSupported(.continuousAutoExposure) {
                    let wanted = Self.devicePoint(point)
                    if !Self.near(device.exposurePointOfInterest, wanted) || device.exposureMode != .continuousAutoExposure {
                        device.exposurePointOfInterest = wanted
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                let bias = Float(settings.exposureBias)
                let target = min(device.maxExposureTargetBias, max(device.minExposureTargetBias, bias))
                if target != device.exposureTargetBias {
                    let start = device.exposureTargetBias
                    let steps = 8
                    for index in 1 ... steps {
                        let value = start + (target - start) * Float(index) / Float(steps)
                        device.setExposureTargetBias(value, completionHandler: nil)
                        Thread.sleep(forTimeInterval: 0.06)
                    }
                }
                if let kelvin = settings.whiteBalanceKelvin, device.isWhiteBalanceModeSupported(.locked) {
                    let wanted = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: Float(kelvin), tint: 0)
                    var gains = device.deviceWhiteBalanceGains(for: wanted)
                    let top = device.maxWhiteBalanceGain
                    gains.redGain = min(top, max(1, gains.redGain))
                    gains.greenGain = min(top, max(1, gains.greenGain))
                    gains.blueGain = min(top, max(1, gains.blueGain))
                    device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                } else if settings.whiteBalanceKelvin == nil, device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            }
        }
    }

    /// Back to the camera's own automatic focus, exposure and white balance.
    func resetAdjustments() async {
        await apply(CameraPlan(focusPoint: CGPoint(x: 0.5, y: 0.5), exposurePoint: CGPoint(x: 0.5, y: 0.5)))
    }

    private static func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01
    }

    /// Upright viewfinder point to the sensor's landscape point of interest. The front camera's viewfinder is
    /// mirrored, so its horizontal axis runs the other way.
    static func devicePoint(_ point: CGPoint, front: Bool = false) -> CGPoint {
        let x = front ? 1 - point.x : point.x
        return CGPoint(x: min(1, max(0, point.y)), y: min(1, max(0, 1 - x)))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        queue.async {
            let continuation = self.pending
            self.pending = nil
            if let data = photo.fileDataRepresentation(), error == nil {
                continuation?.resume(returning: data)
            } else {
                continuation?.resume(throwing: error ?? CaptureError.failed)
            }
        }
    }

    /// Always the last word on a photo: without it a shot cut off by an interruption would leave the shutter waiting.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async {
            self.pending?.resume(throwing: error ?? CaptureError.failed)
            self.pending = nil
        }
    }

    private func configure() -> Bool {
        guard let device = Self.camera(at: .back), let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .balanced
        frames.alwaysDiscardsLateVideoFrames = true
        frames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        frames.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(frames) { session.addOutput(frames) }
        self.device = device
        self.input = input
        Self.startOnMainLens(device)
        watchRotation(of: device)
        watchSession()
        Task { await self.publishDevice(device) }
        return true
    }

    /// The main lens ("1x"), which on a multi-lens iPhone is not the device's lowest zoom.
    private static func startOnMainLens(_ device: AVCaptureDevice) {
        guard let stop = zoomStops(for: device).first(where: { $0.label == 1 }),
              (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = stop.factor
        device.unlockForConfiguration()
    }

    /// The back camera that covers the most lenses (switching between them by zoom), or the front camera.
    static func camera(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        guard position == .back else {
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
                     .builtInWideAngleCamera] {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) { return device }
        }
        return nil
    }

    /// 0.5x when there is an ultra wide lens, 1x the main lens, 2x (a telephoto lens or a crop of the main one).
    static func zoomStops(for device: AVCaptureDevice) -> [ZoomStop] {
        guard device.position == .back else { return [] }
        let hasUltraWide = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        // On a virtual device with an ultra wide lens, zoom factor 1 is the ultra wide; the main lens starts at
        // the first switch-over factor.
        let main = hasUltraWide ? CGFloat(truncating: device.virtualDeviceSwitchOverVideoZoomFactors.first ?? 2) : 1
        var stops: [ZoomStop] = []
        if hasUltraWide { stops.append(ZoomStop(label: 0.5, factor: 1)) }
        stops.append(ZoomStop(label: 1, factor: main))
        if main * 2 <= device.maxAvailableVideoZoomFactor { stops.append(ZoomStop(label: 2, factor: main * 2)) }
        return stops.count > 1 ? stops : []
    }

    /// Follows how the iPhone is held, for level photos and the postcard guide in the viewfinder.
    private func watchRotation(of device: AVCaptureDevice?) {
        guard let device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = coordinator
        rotationWatch = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            let landscape = angle == 0 || angle == 180
            Task { @MainActor in self?.isLandscape = landscape }
        }
    }

    /// Shows the current camera's lenses, flash and position on screen.
    @MainActor private func publishDevice(_ device: AVCaptureDevice) {
        position = device.position
        zoomStops = Self.zoomStops(for: device)
        zoom = 1
        mainFactor = zoomStops.first { $0.label == 1 }?.factor ?? 1
        hasFlash = device.hasFlash
        canSwitchCamera = Self.camera(at: device.position == .back ? .front : .back) != nil
    }

    @MainActor private func publish(_ value: State) { state = value }
}

/// Live preview of the camera, filling its frame.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Changes when the camera switches; the new connection must be turned upright again.
    var position: AVCaptureDevice.Position = .back
    /// The volume buttons (and the Camera Control) take the photo, as in the system camera.
    var shutter: () -> Void = {}

    final class Coordinator { var shutter: () -> Void = {} }
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        let coordinator = context.coordinator
        coordinator.shutter = shutter
        if #available(iOS 17.2, *) {
            view.addInteraction(AVCaptureEventInteraction { [weak coordinator] event in
                if event.phase == .ended { coordinator?.shutter() }
            })
        }
        if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.shutter = shutter
        if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90),
           connection.videoRotationAngle != 90 {
            connection.videoRotationAngle = 90
        }
    }
}

enum PhotoInput {
    enum InputError: LocalizedError {
        case unreadable
        var errorDescription: String? { String(localized: "这张照片打不开，请换一张。") }
    }

    /// The renderers work on an upright image no longer than 1280 pixels on its long edge.
    static let longEdge = 1280

    static func uprightImage(from data: Data, longEdge: Int = longEdge) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw InputError.unreadable
        }
        return image
    }

    /// `uprightImage(from:longEdge:)` off the main thread: decoding a full camera photo takes a noticeable moment.
    static func decoded(_ data: Data, longEdge: Int = longEdge) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) { try uprightImage(from: data, longEdge: longEdge) }.value
    }

    /// An imported photo, decoded off the main thread, with the place and time stored in it.
    static func imported(_ data: Data) async throws -> (photo: CGImage, place: GeoPoint?, date: Date?) {
        try await Task.detached(priority: .userInitiated) { () throws -> (photo: CGImage, place: GeoPoint?, date: Date?) in
            (try uprightImage(from: data), PlaceFinder.location(inPhoto: data), PlaceFinder.date(inPhoto: data))
        }.value
    }

    static func uprightImage(from image: UIImage, longEdge: Int = longEdge) throws -> CGImage {
        let scale = min(1, CGFloat(longEdge) / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let result = drawn.cgImage else { throw InputError.unreadable }
        return result
    }
}
