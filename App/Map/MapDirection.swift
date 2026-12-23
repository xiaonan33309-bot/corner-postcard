import SwiftUI

/// Which way the phone points, in degrees clockwise from north. Apart from the location service, so that the whole
/// map is not laid out again for every turn of the hand.
@MainActor
final class PhoneHeading: ObservableObject {
    @Published var degrees: Double?
}

/// Passes on every turn of the phone while it is on screen.
struct HeadingWatcher: View {
    @ObservedObject var heading: PhoneHeading
    let turned: (Double) -> Void

    var body: some View {
        Color.clear.onChange(of: heading.degrees) { _, degrees in
            if let degrees { turned(degrees) }
        }
    }
}

/// The person on the map: the blue dot everyone knows, with a beam towards where the phone points.
struct PersonDot: View {
    @ObservedObject var heading: PhoneHeading
    /// Which way is up on the map.
    let mapHeading: Double

    var body: some View {
        ZStack {
            if let degrees = heading.degrees {
                Beam()
                    .fill(LinearGradient(colors: [Color.blue.opacity(0.45), Color.blue.opacity(0)], startPoint: .bottom, endPoint: .top))
                    .frame(width: 44, height: 34)
                    .offset(y: -17)
                    .rotationEffect(.degrees(degrees - mapHeading))
            }
            Circle().fill(.white)
                .frame(width: 22, height: 22)
                .shadow(color: Quiet.ink.opacity(0.25), radius: 3, y: 1)
            Circle().fill(Color.blue).frame(width: 15, height: 15)
        }
        .frame(width: 68, height: 68)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(Text("我的位置"))
    }

    /// A cone from the dot outwards.
    private struct Beam: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX - 5, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY - 8))
            path.addLine(to: CGPoint(x: rect.midX + 5, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// Seen only while north is not up: the needle shows where it is, a tap turns the map back.
struct CompassButton: View {
    let mapHeading: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: "arrowtriangle.up.fill").font(.system(size: 8)).foregroundStyle(Quiet.postmark)
                Text(verbatim: "N").font(.system(size: 13, weight: .semibold)).foregroundStyle(Quiet.ink)
            }
            .frame(width: 40, height: 40)
            .rotationEffect(.degrees(-mapHeading))
            .background(Quiet.card, in: Circle())
            .overlay(Circle().strokeBorder(Quiet.ink.opacity(0.06), lineWidth: 0.6))
            .shadow(color: Quiet.ink.opacity(0.08), radius: 10, y: 4)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text("回到正北"))
        .accessibilityIdentifier("compass")
    }
}
