import SwiftUI

/// Where a postcard is on its way to the 街角地图.
enum PublishStage: Equatable, Sendable {
    case checking, preparing
    /// How much of the picture has reached the server, 0 to 1.
    case uploading(Double)
    case arrived

    /// How far the whole way is done, 0 to 1. The upload itself is by far the longest part.
    var fraction: Double {
        switch self {
        case .checking: return 0.06
        case .preparing: return 0.18
        case .uploading(let part): return 0.25 + 0.72 * min(1, max(0, part))
        case .arrived: return 1
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .checking: return "正在检查画面"
        case .preparing: return "正在准备明信片"
        case .uploading: return "正在上传明信片"
        case .arrived: return "已放到街角地图"
        }
    }
}

/// The postcard under way: a paper plane flies along a dotted line to a pin on the map as the upload advances, with
/// the percentage and the current step below. When it arrives the pin turns into a tick.
struct UploadJourney: View {
    let stage: PublishStage
    @Environment(\.accessibilityReduceMotion) private var still

    private var arrived: Bool { stage == .arrived }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let route = Route()
                ZStack {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: still || arrived)) { time in
                        let now = time.date.timeIntervalSinceReferenceDate
                        ZStack {
                            route.stroke(Quiet.dusk.opacity(0.28),
                                         style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 8],
                                                            dashPhase: -now.remainder(dividingBy: 0.9) * 10))
                            pin(pulse: (now / 1.6).truncatingRemainder(dividingBy: 1))
                                .position(Route.point(1, in: proxy.size))
                        }
                    }
                    route.trim(from: 0, to: stage.fraction)
                        .stroke(Quiet.dusk, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(Quiet.dusk)
                        .modifier(Flight(progress: stage.fraction, size: proxy.size))
                        .opacity(arrived ? 0 : 1)
                }
            }
            .frame(height: 92)
            .accessibilityHidden(true)

            Text(verbatim: "\(Int((stage.fraction * 100).rounded()))%")
                .font(Quiet.number(40))
                .foregroundStyle(Quiet.ink)
                .contentTransition(.numericText(value: stage.fraction))
                .padding(.top, 2)
                .accessibilityIdentifier("upload-percent")
            Text(stage.title)
                .font(Quiet.body(15))
                .foregroundStyle(Quiet.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.top, 2)
                .accessibilityIdentifier("upload-stage")
            ZStack(alignment: .leading) {
                Capsule().fill(Quiet.rule)
                GeometryReader { proxy in
                    Capsule().fill(Quiet.dusk).frame(width: max(6, proxy.size.width * stage.fraction))
                }
            }
            .frame(height: 6)
            .padding(.top, 14)
            .accessibilityHidden(true)
        }
        .animation(still ? nil : .easeInOut(duration: 0.5), value: stage)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func pin(pulse: Double) -> some View {
        ZStack {
            if !arrived, !still {
                Circle().stroke(Quiet.dusk.opacity(0.4 * (1 - pulse)), lineWidth: 1.5)
                    .frame(width: 34 + 26 * pulse, height: 34 + 26 * pulse)
            }
            Circle().fill(arrived ? Quiet.green : Quiet.dusk.opacity(0.12)).frame(width: 36, height: 36)
            Image(systemName: arrived ? "checkmark" : "mappin")
                .font(.system(size: 17, weight: arrived ? .medium : .light))
                .foregroundStyle(arrived ? .white : Quiet.dusk)
        }
        .scaleEffect(arrived ? 1.15 : 1)
        .animation(Motion.stamp, value: arrived)
    }

    /// The arc from the lower left to the pin on the right.
    private struct Route: Shape {
        static func ends(in size: CGSize) -> (start: CGPoint, bend: CGPoint, end: CGPoint) {
            (CGPoint(x: 24, y: size.height - 18), CGPoint(x: size.width * 0.45, y: -26), CGPoint(x: size.width - 34, y: size.height * 0.52))
        }

        static func point(_ t: Double, in size: CGSize) -> CGPoint {
            let (a, b, c) = ends(in: size)
            let u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * b.x + t * t * c.x, y: u * u * a.y + 2 * u * t * b.y + t * t * c.y)
        }

        /// The direction of flight.
        static func angle(_ t: Double, in size: CGSize) -> Angle {
            let (a, b, c) = ends(in: size)
            let u = 1 - t
            return .radians(atan2(u * (b.y - a.y) + t * (c.y - b.y), u * (b.x - a.x) + t * (c.x - b.x)))
        }

        func path(in rect: CGRect) -> Path {
            let (a, b, c) = Self.ends(in: rect.size)
            return Path { $0.move(to: a); $0.addQuadCurve(to: c, control: b) }
        }
    }

    /// Keeps the plane on the line while the progress animates.
    private struct Flight: ViewModifier, Animatable {
        var progress: Double
        let size: CGSize

        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        func body(content: Content) -> some View {
            content
                // The symbol itself points up and to the right.
                .rotationEffect(Route.angle(progress, in: size) + .degrees(45))
                .position(Route.point(progress, in: size))
        }
    }
}
