import MapKit
import SwiftUI

/// The way from the person to a postcard's corner, from Apple's directions service.
@MainActor
final class RouteFinder: ObservableObject {
    enum State {
        case finding
        case found(MKRoute, RouteRules.Mode)
        /// The app does not know where the person is.
        case noStart
        /// No way there, or no network.
        case failed
    }

    @Published private(set) var destination: SharedPostcard?
    @Published private(set) var state: State = .finding
    private var search: Task<Void, Never>?

    var route: MKRoute? {
        guard destination != nil, case .found(let route, _) = state else { return nil }
        return route
    }

    func find(_ postcard: SharedPostcard, from start: MapPoint?) {
        search?.cancel()
        destination = postcard
        guard let start else { return state = .noStart }
        state = .finding
        search = Task {
            for mode in RouteRules.modes(distance: start.distance(to: postcard.point)) {
                let request = MKDirections.Request()
                request.source = Self.item(start)
                request.destination = Self.item(postcard.point)
                request.transportType = mode == .walk ? .walking : .automobile
                let route = try? await MKDirections(request: request).calculate().routes.first
                if Task.isCancelled { return }
                if let route { return state = .found(route, mode) }
            }
            state = .failed
        }
    }

    func clear() {
        search?.cancel()
        destination = nil
    }

    private static func item(_ point: MapPoint) -> MKMapItem { MKMapItem(placemark: MKPlacemark(coordinate: point.coordinate)) }

    /// Turn by turn is what Apple Maps is for. On foot when it is close; otherwise as the person usually travels.
    func openAppleMaps() {
        guard let destination else { return }
        let item = Self.item(destination.point)
        item.name = destination.place.isEmpty ? String(localized: "街角") : destination.place
        var walking = false
        if case .found(_, .walk) = state { walking = true }
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey:
            walking ? MKLaunchOptionsDirectionsModeWalking : MKLaunchOptionsDirectionsModeDefault])
    }
}

/// Under the map while a route is on it, in place of 附近: where to, how long and how far.
struct RouteCard: View {
    @ObservedObject var finder: RouteFinder
    let close: () -> Void
    @EnvironmentObject private var images: MapImages

    var body: some View {
        if let postcard = finder.destination {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    PinThumbnail(image: images.image(for: postcard, size: .pin))
                    VStack(alignment: .leading, spacing: 4) {
                        summary
                            .font(Quiet.body(16.5, weight: .semibold)).foregroundStyle(Quiet.ink)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityIdentifier("route-summary")
                        Text(verbatim: postcard.place.isEmpty ? String(localized: "街角") : postcard.place)
                            .font(Typeface.kai(14)).foregroundStyle(Quiet.ink.opacity(0.8))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .light)).foregroundStyle(Quiet.ink)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(Text("关闭"))
                    .accessibilityIdentifier("route-close")
                }
                // Postcards never say exactly where they were taken, so the way cannot either.
                Text("明信片只公开大概位置，路线到附近为止")
                    .font(Quiet.body(12)).foregroundStyle(Quiet.secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DuskButton(title: "用苹果地图导航") { finder.openAppleMaps() }
                    .accessibilityIdentifier("route-apple-maps")
            }
            .padding(14)
            .quietCard(radius: 20)
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder private var summary: some View {
        switch finder.state {
        case .finding: Text("正在找路线")
        case .noStart: Text("还不知道你在哪里")
        case .failed: Text("没有找到过去的路线")
        case .found(let route, let mode):
            let time = RouteRules.time(route.expectedTravelTime), distance = DistanceText.short(route.distance)
            if mode == .walk { Text("步行 \(time) · \(distance)") } else { Text("开车 \(time) · \(distance)") }
        }
    }
}
