import SwiftUI
import UIKit

/// Album colours: the paper sheet the cards are kept on.
enum AlbumPaper {
    static let sheet = Color(red: 0.984, green: 0.973, blue: 0.949)
    static let bar = Color(red: 0.957, green: 0.937, blue: 0.894)
    static let rule = Color(red: 0.886, green: 0.863, blue: 0.812)
    static let border = Color(red: 0.851, green: 0.827, blue: 0.776)
    static let muted = Color(red: 0.443, green: 0.420, blue: 0.376)
    static let faint = Color(red: 0.560, green: 0.537, blue: 0.490)
    static let danger = Color(red: 0.639, green: 0.149, blue: 0.180)
}

/// Makes a postcard read as a real card lying on paper: a sliver of card edge under it, a tight contact
/// shadow and a soft one further down. `lift` raises it: about 1 in the grid, 2 when held up in the viewer.
struct PaperDepth: ViewModifier {
    var lift: CGFloat = 1
    var cornerRadius: CGFloat = 5

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(red: 0.80, green: 0.77, blue: 0.70))
                    .offset(y: 1.4 * max(lift, 0.4))
            }
            .shadow(color: .black.opacity(0.20), radius: 1.2 * lift, y: 1 * lift)
            .shadow(color: Palette.navy.opacity(0.20 + 0.04 * lift), radius: 10 * lift, y: 8 * lift)
    }
}

extension View {
    func paperDepth(_ lift: CGFloat = 1, cornerRadius: CGFloat = 5) -> some View {
        modifier(PaperDepth(lift: lift, cornerRadius: cornerRadius))
    }

    /// Cards kept in an album never sit perfectly square: a small fixed tilt per card, under a degree.
    func albumTilt(_ serial: Int) -> some View {
        rotationEffect(.degrees(Double((serial * 37) % 5 - 2) * 0.45))
    }
}

/// The words under a card: its place (or what to do about a missing one) and when it was taken.
enum AlbumCaption {
    static func place(_ card: Postcard) -> (text: String, missing: Bool) {
        let name = card.place.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return (name, false) }
        if card.location != nil { return (String(localized: "等联网后识别地名"), true) }
        return (String(localized: "没有记录地点"), true)
    }

    static func meta(_ card: Postcard) -> Text {
        Text(verbatim: PostcardFormat.monthDay(card.created) + " · " + PostcardFormat.clock(card.created) + " · ")
            + Text(SkyTime.at(card.created).title)
    }
}

/// One postcard in the grid, drawn from a small decoded copy so the album stays light.
struct AlbumCardTile: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: PostcardStore
    let card: Postcard
    var selecting = false
    var selected = false
    @State private var art: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let art = art ?? store.cachedThumbnail(for: card) {
                        ScaledPostcard(layout: card.layout, content: model.content(for: card, art: art))
                    } else {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.black.opacity(0.06))
                            .aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
                    }
                }
                .paperDepth(selected ? 0.35 : 1)
                .albumTilt(card.serial)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Palette.postBlue, lineWidth: 2.5).padding(-3)
                    }
                }
                if selecting { SelectionMark(on: selected).padding(7) }
            }
            .scaleEffect(selected ? 0.96 : 1)
            .animation(Motion.press, value: selected)
            caption
        }
        .task(id: card.artFile) { art = await store.thumbnail(for: card) }
    }

    private var caption: some View {
        let place = AlbumCaption.place(card)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: place.text)
                .font(Typeface.kaiScaled(14, relativeTo: .subheadline))
                .foregroundStyle(place.missing ? AlbumPaper.faint : Palette.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
            AlbumCaption.meta(card)
                .font(Typeface.kaiScaled(11, relativeTo: .caption2))
                .foregroundStyle(AlbumPaper.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
    }
}

/// The picture alone, cut square, for the 只看画面 view.
struct AlbumArtTile: View {
    @EnvironmentObject private var store: PostcardStore
    let card: Postcard
    var selecting = false
    var selected = false
    @State private var art: UIImage?

    var body: some View {
        Color.black.opacity(0.06)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let art = art ?? store.cachedThumbnail(for: card) {
                    Image(uiImage: art).resizable().scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .paperDepth(selected ? 0.3 : 0.7, cornerRadius: 4)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.postBlue, lineWidth: 3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting { SelectionMark(on: selected).padding(5) }
            }
            .scaleEffect(selected ? 0.94 : 1)
            .animation(Motion.press, value: selected)
            .task(id: card.artFile) { art = await store.thumbnail(for: card) }
    }
}

/// A round mark in the corner of a card while choosing several.
struct SelectionMark: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle().fill(on ? Palette.postBlue : Color.black.opacity(0.2))
            Circle().strokeBorder(.white, lineWidth: 1.5)
            if on {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}

/// A month chapter title: a large month numeral, the year and how many cards.
struct AlbumMonthHeader: View {
    let month: AlbumMonth

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: String(month.month))
                .font(Typeface.numerals(34))
                .foregroundStyle(Palette.navy)
            Text("月")
                .font(Typeface.kaiScaled(15))
                .foregroundStyle(Palette.navy)
            Text(verbatim: String(month.year))
                .font(Typeface.serif(16, italic: true))
                .foregroundStyle(AlbumPaper.muted)
            Spacer()
            Text("\(month.cards.count) 张")
                .font(Typeface.kaiScaled(12, relativeTo: .caption))
                .foregroundStyle(AlbumPaper.muted)
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(AlbumPaper.rule).frame(height: 0.8) }
        .accessibilityElement(children: .combine)
    }
}

/// A place in the 地点 view, drawn like a page of a scenic postmark book: a round mark with the count, the
/// name, the dates, and the latest pictures.
struct AlbumPlaceRow: View {
    @EnvironmentObject private var store: PostcardStore
    let place: AlbumPlace
    /// In selection mode, whether all of this place's cards are chosen; nil otherwise.
    var selection: Bool? = nil

    var body: some View {
        HStack(spacing: 14) {
            if let selection {
                SelectionMark(on: selection)
            }
            ZStack {
                Circle().strokeBorder(ink, style: StrokeStyle(lineWidth: 1.3, dash: place.name == nil ? [3, 2.5] : []))
                Circle().strokeBorder(ink, style: StrokeStyle(lineWidth: 0.8, dash: place.name == nil ? [2, 2] : []))
                    .padding(5)
                VStack(spacing: 0) {
                    Text(verbatim: String(place.cards.count)).font(Typeface.numerals(17)).foregroundStyle(ink)
                    Text("张").font(Typeface.kai(8)).foregroundStyle(ink)
                }
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: place.name ?? String(localized: "还没有地名"))
                    .font(Typeface.kaiScaled(17, relativeTo: .headline))
                    .foregroundStyle(place.name == nil ? AlbumPaper.muted : Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(verbatim: subtitle)
                    .font(Typeface.kaiScaled(12, relativeTo: .caption))
                    .foregroundStyle(AlbumPaper.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                ForEach(place.cards.prefix(2)) { card in
                    PlaceThumb(card: card)
                }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(AlbumPaper.rule).frame(height: 0.8) }
        .contentShape(Rectangle())
    }

    private var ink: Color {
        guard place.name != nil else { return AlbumPaper.faint }
        return SkyTime.at(place.newest) == .night ? Palette.postBlue : Palette.postRed
    }

    private var subtitle: String {
        if place.name == nil { return String(localized: "点开补上地名，写过的地名会出现在推荐里") }
        let newest = PostcardFormat.monthDay(place.newest), oldest = PostcardFormat.monthDay(place.oldest)
        return newest == oldest ? newest : newest + " – " + oldest
    }

    private struct PlaceThumb: View {
        @EnvironmentObject private var store: PostcardStore
        let card: Postcard
        @State private var art: UIImage?

        var body: some View {
            Color.black.opacity(0.06)
                .frame(width: 40, height: 40)
                .overlay { if let art = art ?? store.cachedThumbnail(for: card) { Image(uiImage: art).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .task(id: card.artFile) { art = await store.thumbnail(for: card) }
        }
    }
}

/// The round 拍照 button of the home screen: navy on paper, white over the sky.
struct HomeShutter: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { LensLabel() }
            .buttonStyle(PressableStyle(scale: 0.92))
            .accessibilityLabel(Text("拍照"))
            .accessibilityIdentifier("open-camera")
    }
}

/// The app's one 拍照 button, on the map and in the album: a hairline outer ring, then the dusk-blue lens with a thin
/// inner ring.
struct LensLabel: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(Quiet.dusk.opacity(0.25), lineWidth: 1)
            Circle().fill(Quiet.dusk).padding(5)
            Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.8).padding(10)
            Image(systemName: "camera").font(.system(size: 21, weight: .light)).foregroundStyle(.white)
        }
        .frame(width: 70, height: 70)
        .shadow(color: Quiet.dusk.opacity(0.35), radius: 12, y: 6)
    }
}

/// A labelled icon button on the paper bar.
struct PaperBarButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var tint: Color = Palette.ink
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                QuietGlyph(systemImage: systemImage, size: 16, plate: 34, tint: tint == Palette.ink ? Quiet.dusk : tint)
                Text(title).font(Quiet.body(11)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(tint == Palette.ink ? Quiet.ink.opacity(0.7) : tint)
            }
            .frame(minWidth: 72, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// Undo after removing cards. Disappears on its own after five seconds.
struct UndoBar: View {
    let count: Int
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("已删除 \(count) 张")
                .font(Typeface.kaiScaled(15, relativeTo: .callout))
            Button(action: undo) {
                Text("撤销").font(Typeface.kaiScaled(15, relativeTo: .callout)).bold()
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.white.opacity(0.22), in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("undo")
        }
        .foregroundStyle(.white)
        .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }
}

/// Exports several cards as postcard images, for the photo library or the share sheet.
@MainActor
enum AlbumExport {
    /// Renders the cards one at a time and hands each picture to `use` before drawing the next,
    /// so a long selection never holds more than one full-size postcard in memory.
    static func each(_ cards: [Postcard], model: AppModel, showsCode: Bool,
                     progress: (Int, Int) -> Void = { _, _ in },
                     _ use: (Postcard, UIImage) async throws -> Void) async throws {
        for (index, card) in cards.enumerated() {
            try Task.checkCancellation()
            progress(index + 1, cards.count)
            // Let the progress line draw before the next card is rendered on the main thread.
            await Task.yield()
            guard let draft = await model.draft(for: card),
                  let image = PostcardExporter.image(layout: card.layout, content: model.content(for: draft, showsCode: showsCode))
            else { continue }
            try await use(card, image)
        }
    }

    /// Writes each card to a temporary PNG for the share sheet, one at a time.
    static func shareFiles(_ cards: [Postcard], model: AppModel,
                           progress: (Int, Int) -> Void = { _, _ in }) async throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShareMany", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        try await each(cards, model: model, showsCode: true, progress: progress) { card, image in
            let url = folder.appendingPathComponent(String(localized: "街角明信片") + "-No." + String(card.serial) + ".png")
            try await PostcardExporter.writePNG(image, to: url)
            urls.append(url)
        }
        return urls
    }
}
