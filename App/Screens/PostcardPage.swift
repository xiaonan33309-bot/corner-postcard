import SwiftUI
import UIKit

// What the page of a new postcard and the page of one from the 打卡册 share, so that they are one design: the card on
// a wash of its own colours, where and when under it, its front one tap away, and 分享 at the top
// right, and at the bottom one wide 分享到地图 over the plain buttons.

/// The card's own picture, blurred to a wash of colour behind it, fading into the paper towards the buttons.
struct PostcardBackdrop: View {
    @EnvironmentObject private var store: PostcardStore
    let card: Postcard?
    @State private var art: UIImage?

    var body: some View {
        ZStack {
            Quiet.mist
            if let art {
                Color.clear
                    .overlay { Image(uiImage: art).resizable().scaledToFill() }
                    .clipped()
                    .blur(radius: 60, opaque: true)
                    // Muted, so that a red picture warms the paper and does not turn it pink.
                    .saturation(0.42)
                    .opacity(0.22)
                    .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.8)))
                    .transition(.opacity)
                    .id(card?.artFile)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: card?.artFile) {
            guard let card else { return }
            let small = await store.thumbnail(for: card, longEdge: 160)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { art = small }
        }
    }
}

/// Where and when, centred under the card. Both are recorded by themselves; the place can be corrected with the words
/// in 分享.
struct PostcardCaption: View {
    let card: Postcard
    /// Just taken: its place is being looked up right now.
    var fresh = false

    var body: some View {
        let place = AlbumCaption.place(card)
        VStack(spacing: 7) {
            Text(verbatim: fresh && place.missing && card.location != nil ? String(localized: "正在找地名…") : place.text)
                .font(Typeface.kaiScaled(place.missing ? 17 : 24, relativeTo: .title2))
                .foregroundStyle(place.missing ? Quiet.secondary : Quiet.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: PostcardFormat.dotted(card.created) + "  " + PostcardFormat.clock(card.created))
                .font(Quiet.body(13).monospacedDigit())
                .foregroundStyle(Quiet.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postcard-caption")
    }
}

/// The name of the card's front; a tap opens the six to choose from.
struct FrontPill: View {
    let layout: PostcardLayout
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle").font(.system(size: 13, weight: .light))
                Text(layout.title).font(Quiet.body(14)).lineLimit(1)
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .medium)).opacity(0.7)
            }
            .foregroundStyle(Quiet.dusk)
            .fixedSize()
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(Quiet.card.opacity(0.78), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(Text("版式"))
        .accessibilityValue(Text(layout.title))
        .accessibilityIdentifier("front-pill")
    }
}

/// A white capsule in the page's top corners: the way back on the left, 分享 on the right.
struct PagePill: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Quiet.body(14))
                .foregroundStyle(Quiet.ink)
                .lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Quiet.card, in: Capsule())
                .shadow(color: Quiet.ink.opacity(0.07), radius: 8, y: 3)
        }
        .buttonStyle(PressableStyle())
    }
}

/// The bottom of the page: 分享到地图 as wide as the page, and under it, with room between them, the plain things.
/// Once the card is on the map the wide button only says so, in white; it turns solid again when the card has changed.
struct PostcardBar<Items: View>: View {
    @EnvironmentObject private var map: SharedMapModel
    let card: Postcard
    let publish: () -> Void
    @ViewBuilder let items: () -> Items

    var body: some View {
        VStack(spacing: 14) {
            Group {
                if map.isPublished(card), !map.isOutdated(card) {
                    GhostButton(title: map.buttonTitle(for: card), systemImage: "map.fill", tint: Quiet.dusk, tall: true, action: publish)
                } else {
                    PrimaryButton(title: map.buttonTitle(for: card), systemImage: "map", action: publish)
                }
            }
            .accessibilityIdentifier("publish-map")
            HStack(spacing: 0) { items() }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .modifier(BarPlate())
    }
}

/// The white plate the bottom bar stands on, as on the map.
struct BarPlate: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(Quiet.card)
                .shadow(color: Quiet.ink.opacity(0.07), radius: 18, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

/// One of the plain things: a thin icon over its word, no plate of its own.
struct BarLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 21, weight: .light))
                .frame(height: 28)
            Text(title)
                .font(Quiet.body(12.5))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(Quiet.ink.opacity(0.85))
        .frame(maxWidth: .infinity, minHeight: 58)
        .contentShape(Rectangle())
    }
}

struct BarButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { BarLabel(title: title, systemImage: systemImage) }
            .buttonStyle(PressableStyle())
    }
}

/// The six fronts, each the card itself drawn small, and on a new postcard which part of the picture is kept. The card
/// above the sheet changes with every tap.
struct FrontSheet<Position: View>: View {
    let card: Postcard
    let current: PostcardLayout
    let choose: (PostcardLayout) -> Void
    let done: () -> Void
    @ViewBuilder let position: () -> Position

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Text("版式").font(Quiet.body(16.5, weight: .medium)).foregroundStyle(Quiet.ink).lineLimit(1)
                HStack {
                    Button(action: done) {
                        Text("完成").font(Quiet.body(16)).foregroundStyle(Quiet.dusk).lineLimit(1)
                            .frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("front-done")
                    Spacer()
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 16) {
                ForEach(PostcardLayout.allCases) { layout in
                    Button { choose(layout) } label: { FrontChoice(card: card, layout: layout, chosen: layout == current) }
                        .buttonStyle(PressableStyle())
                        .accessibilityAddTraits(layout == current ? .isSelected : [])
                        .accessibilityLabel(Text(layout.title))
                        .accessibilityIdentifier("front-" + layout.rawValue)
                }
            }
            position()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .sensoryFeedback(.selection, trigger: current)
        .environment(\.colorScheme, .light)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(Quiet.card)
        // The card stays bright above the sheet, so the change is seen.
        .presentationBackgroundInteraction(.enabled)
    }
}

/// One of the six fronts to choose from: the card itself on it, small, with the front's name.
private struct FrontChoice: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    let card: Postcard
    let layout: PostcardLayout
    let chosen: Bool
    @State private var art: UIImage?

    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let art = art ?? store.cachedThumbnail(for: card) {
                    ScaledPostcard(layout: layout, content: model.content(for: card, art: art))
                } else {
                    Quiet.paper.aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            .shadow(color: Quiet.ink.opacity(0.16), radius: 4, y: 2)
            .padding(4)
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Quiet.dusk, lineWidth: 2).opacity(chosen ? 1 : 0)
            }
            Text(layout.title)
                .font(Quiet.body(12.5, weight: chosen ? .medium : .regular))
                .foregroundStyle(chosen ? Quiet.ink : Quiet.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .contentShape(Rectangle())
        .task(id: card.artFile) { art = await store.thumbnail(for: card) }
    }
}
