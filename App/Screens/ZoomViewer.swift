import SwiftUI
import UIKit

/// Full-screen look at the postcard or the drawn picture alone. Pinch to zoom, drag to look around, double-tap to
/// zoom in on a spot or back out.
struct ZoomViewer: View {
    enum Subject: Hashable { case postcard, picture }

    let layout: PostcardLayout
    let content: PostcardContent
    let close: () -> Void
    @State private var subject: Subject = .postcard
    @State private var postcard: UIImage?
    @State private var appeared = false
    @State private var hinting = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                switch subject {
                case .postcard:
                    if let postcard {
                        ZoomableImage(image: postcard, label: String(localized: "明信片"), close: close)
                    } else {
                        ProgressView().tint(.white)
                    }
                case .picture:
                    ZoomableImage(image: content.art, label: String(localized: "画面"), close: close)
                }
            }
            .ignoresSafeArea()
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.94)
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) {
            Text("双指张开或轻点两下放大")
                .font(Typeface.kaiScaled(13, relativeTo: .footnote))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
                .padding(.bottom, 14)
                .opacity(hinting ? 1 : 0)
                .accessibilityHidden(true)
        }
        .statusBarHidden()
        .task { @MainActor in
            // Drawn at export size so the text, postmark and stamp stay sharp when zoomed in.
            postcard = PostcardExporter.image(layout: layout, content: content)
        }
        .task {
            // Said once, then out of the way of the picture.
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(Motion.settle) { hinting = false }
        }
        .onAppear { withAnimation(Motion.reveal) { appeared = true } }
        .sensoryFeedback(.selection, trigger: subject)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Text("关闭")
                    .font(Typeface.kaiScaled(15, relativeTo: .callout))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("zoom-close")
            Spacer()
            HStack(spacing: 2) {
                tab("明信片", .postcard)
                tab("画面", .picture)
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private func tab(_ title: LocalizedStringKey, _ value: Subject) -> some View {
        Button {
            withAnimation(Motion.settle) { subject = value }
        } label: {
            Text(title)
                .font(Typeface.kaiScaled(14, relativeTo: .callout))
                .foregroundStyle(subject == value ? Palette.navy : .white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background {
                    if subject == value { Capsule().fill(.white) }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(subject == value ? .isSelected : [])
        .accessibilityIdentifier(value == .postcard ? "zoom-postcard" : "zoom-picture")
    }
}

/// One finished picture full screen, such as somebody else's postcard: pinch, double-tap, and pull down to close.
struct PictureViewer: View {
    let image: UIImage
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            ZoomableImage(image: image, label: String(localized: "明信片"), close: close).ignoresSafeArea()
            Button(action: close) {
                Text("关闭")
                    .font(Typeface.kaiScaled(15, relativeTo: .callout))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .environment(\.colorScheme, .dark)
            .padding(.leading, 18).padding(.top, 8)
            .accessibilityIdentifier("picture-close")
        }
        .statusBarHidden()
    }
}

/// A UIKit scroll view, which zooms and pans more naturally than SwiftUI gestures: rubber-banding at the edges,
/// momentum, and zooming around the pinch point.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let label: String
    var close: () -> Void = {}

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView()
        view.image = image
        return view
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        if view.image !== image { view.image = image }
        view.imageView.accessibilityLabel = label
        view.onSwipeDown = close
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var fittedSize: CGSize = .zero
    /// Swiping down on a picture that is not zoomed in puts it away, as in Photos.
    var onSwipeDown: () -> Void = {}

    var image: UIImage? {
        didSet {
            imageView.image = image
            fittedSize = .zero
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        decelerationRate = .fast
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedDown))
        swipe.direction = .down
        addGestureRecognizer(swipe)
        panGestureRecognizer.require(toFail: swipe)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image, image.size.width > 0, image.size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        if fittedSize != bounds.size {
            fittedSize = bounds.size
            let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
            // Clear any zoom transform first: the exported postcard is small in points, so on wide phones the fitted
            // scale is above 1 and a plain zoomScale = 1 would be clamped, leaving the old transform in place.
            minimumZoomScale = min(fit, 1)
            maximumZoomScale = max(fit * 6, 1)
            zoomScale = 1
            imageView.transform = .identity
            imageView.frame = CGRect(origin: .zero, size: image.size)
            contentSize = image.size
            minimumZoomScale = fit
            zoomScale = fit
        }
        centerContent()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

    /// Keeps the image in the middle while it is smaller than the screen.
    private func centerContent() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }

    @objc private func swipedDown() {
        if zoomScale <= minimumZoomScale * 1.05 { onSwipeDown() }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer is UISwipeGestureRecognizer { return zoomScale <= minimumZoomScale * 1.05 }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale * 1.05 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let scale = min(maximumZoomScale, minimumZoomScale * 3)
        let point = recognizer.location(in: imageView)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height), animated: true)
    }
}
