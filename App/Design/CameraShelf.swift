import SwiftUI
import UIKit

/// The two buttons beside the shutter, drawn as one pair like the system camera: two equal rounded tiles centred on
/// the shutter's height, each with a short label under it. 打卡册 shows the latest postcard itself; 从相册选 a quiet
/// photo glyph on smoked glass.
enum CameraShelf {
    /// The shutter ring's height, which the side buttons centre their artwork in.
    static let artHeight: CGFloat = 82
    static let width: CGFloat = 84
    static let tile: CGFloat = 54
    static let radius: CGFloat = 15

    static func label(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .regular))
            .tracking(0.3)
            .foregroundStyle(.white.opacity(0.78))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /// Smoked glass with a hairline edge: the empty state of both tiles.
    static func glass(_ systemImage: String) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.white.opacity(0.09))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.8))
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 21, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(width: tile, height: tile)
    }
}

/// 从相册选: a photo glyph on smoked glass.
struct BlankPrintLabel: View {
    var body: some View {
        VStack(spacing: 8) {
            CameraShelf.glass("photo.on.rectangle")
                .frame(height: CameraShelf.artHeight)
            CameraShelf.label("从相册选")
        }
        .frame(width: CameraShelf.width)
        .contentShape(Rectangle())
    }
}

/// 打卡册: the latest postcard as a small rounded thumbnail, like the system camera's last-photo button. A new card
/// pops in with a little bounce; with no cards yet it is a book glyph on smoked glass.
struct PostcardPileButton: View {
    @EnvironmentObject private var store: PostcardStore
    let action: () -> Void

    @State private var image: UIImage?
    @State private var popped = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: CameraShelf.tile, height: CameraShelf.tile)
                            .clipShape(RoundedRectangle(cornerRadius: CameraShelf.radius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: CameraShelf.radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                            .scaleEffect(popped ? 1 : 0.6)
                            .opacity(popped ? 1 : 0)
                    } else {
                        RoundedRectangle(cornerRadius: CameraShelf.radius, style: .continuous)
                            .fill(.white.opacity(0.09))
                            .overlay(RoundedRectangle(cornerRadius: CameraShelf.radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.8))
                            .overlay { PostcardPileGlyph(width: 30, dark: true) }
                            .frame(width: CameraShelf.tile, height: CameraShelf.tile)
                    }
                }
                .frame(height: CameraShelf.artHeight)
                CameraShelf.label("打卡册")
            }
            .frame(width: CameraShelf.width)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text("打卡册，\(store.cards.count) 张"))
        .task(id: store.latest?.id) { await load() }
    }

    private func load() async {
        guard let card = store.latest else {
            image = nil
            return
        }
        let thumb = await store.thumbnail(for: card, longEdge: 200)
        popped = false
        image = thumb
        withAnimation(Motion.stamp) { popped = true }
    }
}

/// The 打卡册 mark: a small pile of two postcards, the front one showing the latest picture (or a soft sky when the
/// album is empty) with a postmark ring in its corner.
struct PostcardPileGlyph: View {
    var image: UIImage?
    /// Width of the front card; the pile is about 1.25 times as wide.
    var width: CGFloat = 30
    /// On the black camera screen the back card is glass, on light screens it is paper.
    var dark = false

    var body: some View {
        let height = width * 0.74
        let corner = width * 0.13
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(dark ? Color.white.opacity(0.16) : Quiet.paper)
                .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.35) : Quiet.ink.opacity(0.12), lineWidth: 0.8))
                .frame(width: width, height: height)
                .rotationEffect(.degrees(-11))
                .offset(x: -width * 0.1, y: width * 0.04)
            front(corner: corner)
                .frame(width: width, height: height)
                .rotationEffect(.degrees(6))
                .offset(x: width * 0.08, y: -width * 0.04)
                .shadow(color: .black.opacity(dark ? 0.35 : 0.14), radius: width * 0.08, y: width * 0.04)
        }
        .frame(width: width * 1.3, height: width * 1.05)
        .accessibilityHidden(true)
    }

    private func front(corner: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [Color(red: 0.62, green: 0.74, blue: 0.86), Color(red: 0.93, green: 0.86, blue: 0.78)],
                                   startPoint: .top, endPoint: .bottom)
                        .overlay(alignment: .bottom) {
                            // A low skyline so the empty pile still reads as a street postcard.
                            HStack(alignment: .bottom, spacing: width * 0.03) {
                                ForEach([0.34, 0.5, 0.28, 0.42], id: \.self) { h in
                                    Rectangle().fill(Quiet.dusk.opacity(0.55)).frame(width: width * 0.13, height: width * h * 0.6)
                                }
                            }
                        }
                }
            }
            .padding(width * 0.06)
            .background(.white)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            Circle()
                .strokeBorder(Quiet.postmark.opacity(0.85), lineWidth: max(0.8, width * 0.03))
                .frame(width: width * 0.24, height: width * 0.24)
                .padding(width * 0.08)
        }
    }
}
