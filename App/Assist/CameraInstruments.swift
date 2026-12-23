import SwiftUI

// The instruments AI 构图 shows while it adjusts the camera, in the panel under the viewfinder (nothing is drawn
// over the picture itself). They are drawn the way the system camera draws its own: yellow marks, dials that
// turn under a fixed mark with their numbers counting, a level line that closes up, round dials that fill.
// Each one moves in step with the real change on the picture, so the person sees what is being done.

enum CameraInk {
    /// The system camera's yellow.
    static let yellow = Color(red: 1.0, green: 0.8, blue: 0.04)
}

/// Runs `change` with `animation` just after the view first appears, so the start value is drawn first.
private struct AnimateOnAppear: ViewModifier {
    let animation: Animation
    let change: () -> Void

    func body(content: Content) -> some View {
        content.onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                withAnimation(animation) { change() }
            }
        }
    }
}

extension View {
    fileprivate func animateOnAppear(_ animation: Animation, _ change: @escaping () -> Void) -> some View {
        modifier(AnimateOnAppear(animation: animation, change: change))
    }
}

// MARK: A small picture of the viewfinder

/// A small 3:4 outline of the viewfinder with faint thirds, for showing where something is without drawing on the
/// picture itself.
struct MiniFinder<Content: View>: View {
    @ViewBuilder var content: (CGSize) -> Content

    static var size: CGSize { CGSize(width: 42, height: 56) }

    var body: some View {
        ZStack {
            Canvas { context, size in
                var grid = Path()
                for f in [1.0 / 3.0, 2.0 / 3.0] {
                    grid.move(to: CGPoint(x: size.width * f, y: 0)); grid.addLine(to: CGPoint(x: size.width * f, y: size.height))
                    grid.move(to: CGPoint(x: 0, y: size.height * f)); grid.addLine(to: CGPoint(x: size.width, y: size.height * f))
                }
                context.stroke(grid, with: .color(.white.opacity(0.22)), lineWidth: 0.6)
            }
            RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1)
            content(Self.size)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// Where the subject was and the composition point it goes to: a dot that slides onto its point.
struct PlaceInstrument: View {
    let to: CGPoint
    @State private var at: CGPoint

    init(from: CGPoint, to: CGPoint) {
        self.to = to
        _at = State(initialValue: from)
    }

    var body: some View {
        MiniFinder { size in
            Circle().strokeBorder(CameraInk.yellow, lineWidth: 1.2)
                .frame(width: 12, height: 12)
                .position(x: to.x * size.width, y: to.y * size.height)
            Circle().fill(CameraInk.yellow)
                .frame(width: 6, height: 6)
                .position(x: at.x * size.width, y: at.y * size.height)
        }
        .animateOnAppear(.easeInOut(duration: 0.7)) { at = to }
    }
}

/// Where it focuses: a yellow square drops onto that point of the small viewfinder and blinks while it focuses.
struct FocusInstrument: View {
    let point: CGPoint
    @State private var landed = false
    @State private var dim = false

    var body: some View {
        MiniFinder { size in
            Rectangle().strokeBorder(CameraInk.yellow, lineWidth: 1.2)
                .frame(width: 14, height: 14)
                .scaleEffect(landed ? 1 : 2)
                .opacity(landed ? (dim ? 0.4 : 1) : 0)
                .position(x: point.x * size.width, y: point.y * size.height)
        }
        .animateOnAppear(.spring(response: 0.3, dampingFraction: 0.68)) { landed = true }
        .task {
            // Two blinks while it focuses, then it stays lit.
            try? await Task.sleep(for: .milliseconds(340))
            for index in 0 ..< 4 {
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.11)) { dim = index % 2 == 0 }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }
}

// MARK: Found

/// The name of what it found, landing as a yellow tag.
struct FoundInstrument: View {
    let title: String
    @State private var landed = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "viewfinder").font(.system(size: 15, weight: .semibold))
            Text(title).font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 12).frame(height: 32)
        .background(CameraInk.yellow, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .scaleEffect(landed ? 1 : 1.4)
        .opacity(landed ? 1 : 0)
        .animateOnAppear(.spring(response: 0.35, dampingFraction: 0.65)) { landed = true }
    }
}

// MARK: Level

/// The system camera's level: the middle of the line tilts with the picture and closes up, yellow, once the
/// picture is straight.
struct LevelLine: View, Animatable {
    /// Degrees the picture is still off level.
    var tilt: Double

    var animatableData: Double {
        get { tilt }
        set { tilt = newValue }
    }

    var body: some View {
        let level = abs(tilt) < 0.25
        VStack(spacing: 4) {
            Text(level ? String(localized: "水平") : abs(tilt).formatted(.number.precision(.fractionLength(1))) + "°")
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(level ? CameraInk.yellow : .white)
            Canvas { context, size in
                let mid = CGPoint(x: size.width / 2, y: size.height / 2)
                let colour = level ? CameraInk.yellow : Color.white
                var sides = Path()
                sides.move(to: CGPoint(x: 0, y: mid.y))
                sides.addLine(to: CGPoint(x: mid.x - (level ? 0 : 34), y: mid.y))
                sides.move(to: CGPoint(x: mid.x + (level ? 0 : 34), y: mid.y))
                sides.addLine(to: CGPoint(x: size.width, y: mid.y))
                context.stroke(sides, with: .color(colour.opacity(level ? 1 : 0.7)), lineWidth: 1.5)
                // The tilt is drawn three times larger, so a small turn shows on a short line.
                let angle = tilt * 3 * .pi / 180
                let half = 30.0
                var centre = Path()
                centre.move(to: CGPoint(x: mid.x - half * cos(angle), y: mid.y - half * sin(angle)))
                centre.addLine(to: CGPoint(x: mid.x + half * cos(angle), y: mid.y + half * sin(angle)))
                context.stroke(centre, with: .color(colour), lineWidth: 2)
            }
            .frame(width: 150, height: 26)
        }
    }
}

/// The level line turning straight from `from` degrees.
struct LevelInstrument: View {
    @State private var tilt: Double

    init(from: Double) {
        _tilt = State(initialValue: from)
    }

    var body: some View {
        LevelLine(tilt: tilt)
            .animateOnAppear(.easeInOut(duration: 0.7)) { tilt = 0 }
    }
}

// MARK: Dials

/// A dial like the system camera's zoom and exposure dials: the scale turns under a fixed yellow mark and the
/// number above counts to the new value.
struct RulerDial: View, Animatable {
    var value: Double
    let range: ClosedRange<Double>
    /// Distance between the small ticks, in the dial's units, and every how many ticks a long one comes.
    let tick: Double
    let major: Int
    let title: String
    var width: CGFloat = 160
    /// Shown instead of the title, so the dial reads the same in every language.
    var systemImage: String?
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage).foregroundStyle(.white.opacity(0.85))
                } else {
                    Text(title).foregroundStyle(.white.opacity(0.85))
                }
                Text(format(value)).monospacedDigit().foregroundStyle(CameraInk.yellow)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(format(value)))
            .font(.system(size: 13, weight: .semibold))
            Canvas { context, size in
                let spacing = 8.0
                let mid = size.width / 2
                let first = Int((range.lowerBound / tick).rounded(.down))
                let last = Int((range.upperBound / tick).rounded(.up))
                for index in first ... last {
                    let at = Double(index) * tick
                    let x = mid + (at - value) / tick * spacing
                    guard x > -4, x < size.width + 4 else { continue }
                    let long = index % major == 0
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: long ? 3 : 8))
                    line.addLine(to: CGPoint(x: x, y: 16))
                    context.stroke(line, with: .color(.white.opacity(long ? 0.95 : 0.55)), lineWidth: long ? 1.4 : 1)
                    if long {
                        context.draw(Text(format(at)).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.75)),
                                     at: CGPoint(x: x, y: 25))
                    }
                }
                var mark = Path()
                mark.move(to: CGPoint(x: mid, y: 0)); mark.addLine(to: CGPoint(x: mid, y: 19))
                context.stroke(mark, with: .color(CameraInk.yellow), lineWidth: 2.2)
            }
            .frame(width: width, height: 31)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
    }

    static func ev(_ value: Double) -> String {
        (value >= 0 ? "+" : "−") + abs(value).formatted(.number.precision(.fractionLength(1)))
    }
}

/// The zoom dial turning from one zoom to the next, in step with the picture.
struct ZoomInstrument: View {
    let to: Double
    var width: CGFloat = 160
    @State private var zoom = 1.0

    var body: some View {
        RulerDial(value: zoom, range: 1 ... 2, tick: 0.1, major: 5, title: String(localized: "变焦"), width: width,
                  systemImage: "plus.magnifyingglass",
                  format: { $0.formatted(.number.precision(.fractionLength(1))) + "×" })
            .animateOnAppear(.easeInOut(duration: 0.7)) { zoom = to }
    }
}

/// The exposure dial turning to the new EV, with the system camera's sun beside it.
struct ExposureInstrument: View {
    let to: Double
    @State private var ev = 0.0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 18))
                .foregroundStyle(CameraInk.yellow)
                .rotationEffect(.degrees(ev * 45))
            RulerDial(value: ev, range: -2 ... 2, tick: 0.1, major: 5, title: String(localized: "曝光"), width: 200,
                      systemImage: "plusminus",
                      format: RulerDial.ev)
        }
        .animateOnAppear(.easeInOut(duration: 0.6).delay(0.1)) { ev = to }
    }
}

// MARK: Colour

/// Round dials, as in the system's photo adjustments, filling to each change of colour and contrast.
struct ColourInstrument: View {
    let notes: [CameraNote]
    @State private var done = 0.0

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(notes.prefix(4).enumerated()), id: \.offset) { _, note in
                AdjustKnob(note: note, progress: done)
            }
        }
        .animateOnAppear(.easeInOut(duration: 0.8)) { done = 1 }
    }
}

struct AdjustKnob: View, Animatable {
    let note: CameraNote
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// How far round the ring the change goes.
    private var fill: Double {
        switch note.kind {
        case .whiteBalance: return 1
        case .exposure: return min(1, abs(note.value) / 2)
        default: return min(1, abs(note.value) / 0.3)
        }
    }

    private var valueText: String {
        switch note.kind {
        case .whiteBalance: return "\(Int(note.value))K"
        case .exposure: return RulerDial.ev(note.value * progress)
        case .focus: return ""
        default: return "+" + Int((note.value * progress * 100).rounded()).formatted()
        }
    }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
                Circle().trim(from: 0, to: fill * progress)
                    .stroke(CameraInk.yellow, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: note.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(progress > 0.5 ? CameraInk.yellow : .white)
            }
            .frame(width: 34, height: 34)
            Text(valueText)
                .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundStyle(CameraInk.yellow)
                .opacity(note.kind == .whiteBalance ? progress : 1)
        }
        .frame(minWidth: 40)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(note.title))
    }
}

// MARK: The camera's buttons around the viewfinder

/// One of the camera's settings in the row under the viewfinder, like the system camera's controls: a round
/// button with the setting's mark and its value under it. While AI 构图 adjusts it, it lights yellow, pulses and
/// its value counts to the new one; once AI has set it, its value stays yellow.
struct ParamButton: View, Animatable {
    let title: String
    let systemImage: String?
    /// The number shown, animated as it changes; nil shows `text`.
    var value: Double?
    var text: String = ""
    var format: (Double) -> String = { "\($0)" }
    var adjusting = false
    var setByAI = false
    var selected = false
    var action: () -> Void = {}

    var animatableData: Double {
        get { value ?? 0 }
        set { if value != nil { value = newValue } }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    Circle().fill(.white.opacity(selected ? 0.24 : 0.12))
                    Circle().strokeBorder(adjusting ? CameraInk.yellow : .white.opacity(0.0), lineWidth: 1.6)
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 15, weight: .medium))
                    } else {
                        Text(label).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, 3)
                    }
                }
                .foregroundStyle(adjusting || setByAI ? CameraInk.yellow : .white)
                .frame(width: 38, height: 38)
                .scaleEffect(adjusting ? 1.12 : 1)
                Text(systemImage == nil ? title : label)
                    .font(.system(size: 10, weight: .medium)).monospacedDigit()
                    .foregroundStyle(adjusting || setByAI ? CameraInk.yellow : .white.opacity(0.75))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(minWidth: 46)
        }
        .buttonStyle(PressableStyle())
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: adjusting)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(label))
    }

    private var label: String { value.map(format) ?? text }
}

/// The AI 构图 switch in the bar above the picture. It reads as a switch: a pill with the AI mark, its name and a
/// small toggle that slides, yellow when on, like the system camera's own mode switches. The mark sparkles while
/// AI is looking or adjusting.
struct AISwitch: View {
    let isOn: Bool
    let working: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .symbolEffect(.pulse, isActive: isOn && working)
                Text(verbatim: "AI").font(.system(size: 14, weight: .bold))
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? Color.black.opacity(0.25) : Color.white.opacity(0.25))
                    Circle().fill(isOn ? Color.black : Color.white).padding(2)
                }
                .frame(width: 30, height: 18)
            }
            .foregroundStyle(isOn ? .black : .white)
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 34)
            .background(isOn ? AnyShapeStyle(CameraInk.yellow) : AnyShapeStyle(Color.white.opacity(0.14)), in: Capsule())
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isOn)
        }
        .buttonStyle(PressableStyle())
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(Text("AI 构图"))
        .accessibilityValue(Text(isOn ? LocalizedStringKey("已打开") : LocalizedStringKey("已关闭")))
        .accessibilityIdentifier("ai-compose")
    }
}

/// The exposure dial the person drags, like the system camera's: slide left for darker, right for brighter.
struct ExposureDragDial: View {
    let value: Double
    let change: (Double) -> Void
    @State private var start: Double?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.max.fill").font(.system(size: 18)).foregroundStyle(CameraInk.yellow)
            RulerDial(value: value, range: -2 ... 2, tick: 0.1, major: 5, title: String(localized: "曝光"), width: 200,
                      systemImage: "plusminus",
                      format: RulerDial.ev)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let from = start ?? value
                    start = from
                    // 8 points a tick of 0.1 EV; dragging the scale left brings brighter values under the mark.
                    let next = (from - Double(drag.translation.width) / 80).clamped(to: -2 ... 2)
                    change((next * 10).rounded() / 10)
                }
                .onEnded { _ in start = nil }
        )
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("曝光"))
        .accessibilityValue(Text(RulerDial.ev(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: change(min(2, value + 0.1))
            case .decrement: change(max(-2, value - 0.1))
            @unknown default: break
            }
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}
