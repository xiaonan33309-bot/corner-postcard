import SwiftUI
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// One postcard front at its 332 x 221 design size. Scale it with `ScaledPostcard` or render it with
/// `PostcardExporter`.
struct PostcardFront: View {
    let layout: PostcardLayout
    let content: PostcardContent
    /// Shows a grey hint where the message will go, for previews on screen.
    var showsHint = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch layout {
            case .scenic: scenic
            case .margin: margin
            case .instant: instant
            case .airmail: airmail
            case .ticket: ticket
            case .fullBleed: fullBleed
            }
        }
        .frame(width: PostcardFormat.size.width, height: PostcardFormat.size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .environment(\.colorScheme, .light)
    }

    // MARK: Fronts

    /// 風景印 card: picture on the left, a postage stamp and vertical writing on the right.
    private var scenic: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.965, green: 0.937, blue: 0.878)
            art.place(10, 10, 186, 201)
            stamp(40, 50).place(280, 12, 40, 50)
            // Only the ring runs over the stamp: its picture is dark, and the place name must stay readable.
            postmark.rotationEffect(.degrees(-10)).place(218, 26, 70, 70)
            if content.showsDate {
                VerticalText(text: PostcardFormat.chineseDay(content.date), size: 8.5, width: 14, height: 84,
                             color: Color(red: 0.545, green: 0.498, blue: 0.416))
                    .place(206, 100, 14, 84)
            }
            VerticalText(text: messageOrHint(String(localized: "分享时写几句话")), size: 12, width: 96, height: 86,
                         color: messageColor(Palette.ink))
                .place(224, 100, 96, 86, alignment: .topTrailing)
            signature(size: 24).place(208, 186)
        }
    }

    /// White margin: inset picture, large italic date and a thin rule beside the message.
    private var margin: some View {
        ZStack(alignment: .topLeading) {
            Palette.paper
            art.place(16, 16, 300, 132)
            pictureMark(on: CGRect(x: 16, y: 16, width: 300, height: 132), angle: 8, size: 58,
                        at: [(252, 86), (22, 86), (252, 20), (22, 20)])
            if content.showsDate {
                Text(PostcardFormat.monthDay(content.date))
                    .font(Typeface.serif(34, italic: true))
                    .foregroundStyle(Palette.navy)
                    .place(18, 156)
            }
            Rectangle().fill(Color(red: 0.851, green: 0.812, blue: 0.741)).place(96, 162, 1, 23)
            Text(messageOrHint(String(localized: "分享时在这里写几句话")))
                .font(Typeface.kai(13)).lineSpacing(3)
                .foregroundStyle(messageColor(Palette.ink))
                .minimumScaleFactor(0.5)
                .place(108, 157, 208, 40)
            Text(content.placeText + " · " + PostcardFormat.year(content.date) + " · " + PostcardFormat.clock(content.date))
                .font(Typeface.kai(8.5)).tracking(1.5)
                .foregroundStyle(Palette.muted)
                .lineLimit(1).minimumScaleFactor(0.6)
                .place(18, 196, 214, 12)
            signature(size: 26).frame(width: 316, alignment: .trailing).place(0, 188)
        }
    }

    /// Instant wide film: picture in the frame, message written on the wide bottom margin.
    private var instant: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.992, green: 0.988, blue: 0.976), Color(red: 0.953, green: 0.945, blue: 0.925)],
                           startPoint: .top, endPoint: .bottom)
            art.overlay(Rectangle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
                .overlay(LinearGradient(colors: [.black.opacity(0.14), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.06)))
                .place(14, 14, 304, 150)
            pictureMark(on: CGRect(x: 14, y: 14, width: 304, height: 150), angle: -12, size: 62,
                        at: [(248, 112), (20, 98), (250, 20), (20, 20)])
            Text(messageOrHint(String(localized: "分享时在这里写几句话")))
                .font(Typeface.kai(13.5)).lineSpacing(3)
                .foregroundStyle(messageColor(Color(red: 0.157, green: 0.227, blue: 0.478)))
                .minimumScaleFactor(0.5)
                .place(18, 171, 204, 42)
            if content.showsDate {
                Text(PostcardFormat.englishDay(content.date))
                    .font(Typeface.serif(11, italic: true))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 314, alignment: .trailing)
                    .place(0, 174)
            }
            signature(size: 26).frame(width: 316, alignment: .trailing).place(0, 190)
        }
    }

    /// Par avion: striped border, a mounted photo with corners, stamp and ruled lines.
    private var airmail: some View {
        ZStack(alignment: .topLeading) {
            AirmailBorder()
            Palette.paper.place(7, 7, 318, 207)
            ZStack {
                Color.white
                art.padding(5)
                PhotoCorners()
            }
            .frame(width: 168, height: 126)
            .rotationEffect(.degrees(-2.5))
            .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
            .place(18, 20, 168, 126)
            Text("PAR\nAVION\n航空")
                .font(Typeface.numerals(8.5)).tracking(1.2).lineSpacing(1)
                .foregroundStyle(Color(red: 0.137, green: 0.251, blue: 0.557))
                .place(200, 18)
            stamp(38, 48).place(278, 16, 38, 48)
            postmark.rotationEffect(.degrees(-14)).place(227, 10, 58, 58)
            RuledLines(spacing: 22, color: Color(red: 0.851, green: 0.812, blue: 0.741)).place(200, 74, 116, 88)
            Text(messageOrHint(String(localized: "分享时在这里写几句话")))
                .font(Typeface.kai(13)).lineSpacing(22 - 13 * 1.2)
                .foregroundStyle(messageColor(Palette.ink))
                .minimumScaleFactor(0.5)
                .place(200, 76, 116, 88)
            if content.showsDate {
                Text(content.placeText + ", " + PostcardFormat.englishDay(content.date))
                    .font(Typeface.serif(11, italic: true))
                    .foregroundStyle(Color(red: 0.365, green: 0.353, blue: 0.416))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .place(22, 190, 210, 16)
            }
            signature(size: 26).frame(width: 316, alignment: .trailing).place(0, 182)
        }
    }

    /// Railway hard ticket: picture, route line, ruled message and a stub with the serial number.
    private var ticket: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.945, green: 0.910, blue: 0.831)
            art.clipShape(RoundedRectangle(cornerRadius: 3)).place(10, 10, 220, 126)
            HStack(spacing: 6) {
                Text(content.placeText).lineLimit(1).minimumScaleFactor(0.6)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .regular))
                Text("给你").fixedSize()
            }
            .font(Typeface.kai(13).weight(.bold)).tracking(1.3)
            .foregroundStyle(Palette.ink)
            .place(12, 141, 218, 20)
            RuledLines(spacing: 21, color: Color(red: 0.47, green: 0.376, blue: 0.235).opacity(0.25)).place(12, 166, 218, 44)
            Text(messageOrHint(String(localized: "分享时在这里写几句话")))
                .font(Typeface.kai(12.5)).lineSpacing(21 - 12.5 * 1.2)
                .foregroundStyle(messageColor(Palette.ink))
                .minimumScaleFactor(0.5)
                .place(12, 167, 218, 44)
            Perforation().place(240, 0, 2, 221)
            VStack(spacing: 3) {
                Text("打卡券").font(Typeface.kai(12).weight(.bold)).tracking(4)
                Text("NO. " + PostcardFormat.serial(content.serial, digits: 6))
                    .font(Typeface.numerals(8.5)).tracking(1.7).foregroundStyle(Palette.ticketRed)
                if content.showsDate {
                    Text(PostcardFormat.monthDay(content.date)).font(Typeface.numerals(30)).padding(.top, 7)
                    Text(PostcardFormat.year(content.date) + " · " + PostcardFormat.clock(content.date))
                        .font(Typeface.numerals(7.5)).tracking(0.9)
                        .foregroundStyle(Color(red: 0.49, green: 0.447, blue: 0.373))
                }
            }
            .foregroundStyle(Palette.ink)
            .frame(width: 74)
            .place(248, 12)
            postmark.rotationEffect(.degrees(-16)).place(258, 133, 58, 58)
            signature(size: 22).frame(width: 320, alignment: .trailing).place(0, 190)
        }
        .compositingGroup()
    }

    /// The anime picture alone with the postmark in white.
    private var fullBleed: some View {
        ZStack(alignment: .topLeading) {
            art.place(0, 0, 332, 221)
            pictureMark(on: CGRect(x: 0, y: 0, width: 332, height: 221), angle: -8, size: 58,
                        at: [(262, 151), (12, 151), (262, 12), (12, 12)])
        }
    }

    // MARK: Pieces

    private var art: some View { FilledImage(image: content.art, focus: content.focus(in: layout.window)) }

    private func stamp(_ width: CGFloat, _ height: CGFloat) -> some View {
        PostageStamp(art: content.art, focus: content.focus(in: CGSize(width: width - 10, height: height - 10)))
    }

    /// The ink is multiplied into the paper and picture like a real stamp; the code window sits on top unblended so it
    /// keeps full contrast over dark pictures.
    private var postmark: some View { postmark(ink: layout.ink) }

    private func postmark(ink: Color) -> some View {
        ZStack {
            BrandPostmark(ink: ink, date: content.date, place: content.placeText, serial: content.serial,
                          lineArt: content.lineArt, showsCode: content.showsCode, part: .mark)
                .blendMode(.multiply)
            if content.showsCode {
                BrandPostmark(ink: ink, date: content.date, place: content.placeText, serial: content.serial,
                              showsCode: true, part: .code)
            }
        }
    }

    /// A postmark that lies on the picture: at the first of its places, or the next one that leaves every face free,
    /// and in white where the picture under it is too dark for ink to be read.
    private func pictureMark(on window: CGRect, angle: Double, size: CGFloat, at places: [(CGFloat, CGFloat)]) -> some View {
        let tone = content.art.tone, image = content.art.size, focus = content.focus(in: window.size)
        func isWhite(_ spot: CGRect) -> Bool {
            let part = PostmarkPlacement.part(under: spot, window: window, image: image, focus: focus)
            // The bare picture is stamped in white unless it is nearly white itself.
            return (tone?.mean(in: part) ?? 0.6) < (layout == .fullBleed ? 0.78 : 0.5)
        }
        let spots = places.map { place in
            var spot = CGRect(x: place.0, y: place.1, width: size, height: size)
            // White ink would vanish on the paper below the picture.
            if spot.maxY > window.maxY, isWhite(spot) { spot.origin.y = window.maxY - size }
            return spot
        }
        let spot = PostmarkPlacement.choose(spots, window: window, image: image, focus: focus, faces: content.scene.faces)
        return Group {
            if isWhite(spot) {
                BrandPostmark(ink: .white, date: content.date, place: content.placeText, serial: content.serial,
                              lineArt: content.lineArt, showsCode: content.showsCode,
                              codeBackground: .white, codeForeground: Palette.navy)
                    .shadow(color: .black.opacity(0.25), radius: 2)
            } else {
                postmark(ink: layout == .fullBleed ? Palette.postBlue : layout.ink)
            }
        }
        .rotationEffect(.degrees(angle))
        .place(spot.minX, spot.minY, size, size)
        .animation(Motion.settle, value: spot)
    }

    private func messageOrHint(_ hint: String) -> String {
        let text = content.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return showsHint ? hint : "" }
        return text
    }

    private func messageColor(_ color: Color) -> Color {
        content.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color(red: 0.714, green: 0.671, blue: 0.596) : color
    }

    @ViewBuilder
    private func signature(size: CGFloat) -> some View {
        if content.showsSignature {
            if let drawn = content.signatureImage {
                Image(uiImage: drawn)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.navy)
                    .frame(height: size * 0.95)
            } else if !content.signatureName.isEmpty {
                Text(content.signatureName)
                    .font(Typeface.signature(size))
                    .foregroundStyle(Palette.navy)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

private var toneKey: UInt8 = 0

extension UIImage {
    /// How bright each part of the picture is, worked out once and kept with it.
    var tone: PictureTone? {
        if let kept = objc_getAssociatedObject(self, &toneKey) as? PictureTone { return kept }
        guard let cgImage else { return nil }
        let side = PictureTone.side
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let tone = PictureTone(light: pixels.map { Float($0) / 255 })
        objc_setAssociatedObject(self, &toneKey, tone, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return tone
    }
}

/// An image that fills whatever frame it is given and is cropped to it.
struct FilledImage: View {
    let image: UIImage
    /// The point of the image (0...1) kept as close to the middle of the frame as the image allows.
    var focus: CGPoint = CGPoint(x: 0.5, y: 0.5)

    var body: some View {
        GeometryReader { proxy in
            let box = proxy.size
            let shown = Self.filledSize(of: image.size, in: box)
            Image(uiImage: image)
                .resizable()
                .frame(width: shown.width, height: shown.height)
                .offset(x: Self.edge(focus.x, shown: shown.width, box: box.width),
                        y: Self.edge(focus.y, shown: shown.height, box: box.height))
        }
        .clipped()
    }

    nonisolated static func filledSize(of image: CGSize, in box: CGSize) -> CGSize {
        let scale = max(box.width / max(image.width, 1), box.height / max(image.height, 1))
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// Where the image's leading (or top) edge goes so `focus` sits in the middle, without showing a gap.
    nonisolated static func edge(_ focus: CGFloat, shown: CGFloat, box: CGFloat) -> CGFloat {
        min(0, max(box - shown, box / 2 - focus * shown))
    }
}

/// Text set top to bottom in columns that run right to left, as on a Japanese postcard. The type shrinks until
/// every column fits the given width, so a long message never spills onto the picture.
struct VerticalText: View {
    let text: String
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    let color: Color
    var minimumSize: CGFloat = 6

    private static let vertical: [Character: Character] = [
        "，": "︐", "。": "︒", "、": "︑", "：": "︓", "；": "︔", "！": "︕", "？": "︖",
        "「": "﹁", "」": "﹂", "『": "﹃", "』": "﹄", "（": "︵", "）": "︶", "—": "︱", "…": "︙",
        "(": "︵", ")": "︶", ",": "︐", ".": "︒", "!": "︕", "?": "︖", "~": "≀", "～": "≀"
    ]

    /// Marks that never begin a column, and marks that never end one.
    private static let closing = Set("︐︒︑︓︔︕︖﹂﹄︶︙︱≀")
    private static let opening = Set("﹁﹃︵")

    static func columnWidth(_ size: CGFloat) -> CGFloat { size * 1.625 }

    static func columns(_ text: String, size: CGFloat, height: CGFloat) -> [[Character]] {
        columns(text, size: size, height: height, wordStarts: wordStarts(text))
    }

    static func columns(_ text: String, size: CGFloat, height: CGFloat, wordStarts starts: Set<Int>) -> [[Character]] {
        let perColumn = max(1, Int(height / (size * 1.08)))
        let characters = Array(text)
        var result: [[Character]] = [[]]
        // For each glyph in the current column: may a column begin with it (it starts a word)?
        var startsWord: [Bool] = []
        // The same for the column before it, in the same paragraph.
        var previous: [Bool] = []
        for (index, character) in characters.enumerated() {
            if character == "\n" {
                fillLastColumn(&result, starts: startsWord, before: previous)
                result.append([]); startsWord = []; previous = []
                continue
            }
            let glyph = vertical[character] ?? character
            if result[result.count - 1].count == perColumn {
                // The characters before a comma or a full stop go to the next column with it, and an opening quote
                // goes with what it opens.
                var column = result.removeLast(), carried: [Character] = []
                var carriedStarts: [Bool] = []
                while column.count > 1, let last = column.last, opening.contains(last) || closing.contains(carried.first ?? glyph) {
                    carried.insert(column.removeLast(), at: 0)
                    carriedStarts.insert(startsWord.removeLast(), at: 0)
                }
                // A word is not split across two columns (叶|子): if the next glyph continues a word, the start of
                // that word moves over too, as long as no more than three glyphs move and the column stays at least
                // half full.
                if carried.isEmpty, !starts.contains(index), !closing.contains(glyph) {
                    var back = startsWord.count - 1
                    while back > 0, !startsWord[back] { back -= 1 }
                    let moved = column.count - back
                    if back > 0, moved <= 3, back * 2 >= perColumn {
                        carried = Array(column[back...])
                        carriedStarts = Array(startsWord[back...])
                        column.removeLast(moved)
                    }
                }
                result += [column, carried]
                previous = Array((startsWord + carriedStarts).prefix(column.count))
                startsWord = carriedStarts
            }
            result[result.count - 1].append(glyph)
            startsWord.append(starts.contains(index) || !isHan(character))
        }
        fillLastColumn(&result, starts: startsWord, before: previous)
        return result.filter { !$0.isEmpty }
    }

    /// A paragraph does not end in a column with a single character (孤字, clreq): the word before it comes along.
    private static func fillLastColumn(_ columns: inout [[Character]], starts: [Bool], before previous: [Bool]) {
        guard columns.count > 1, let last = columns.last, !previous.isEmpty, last.filter({ !closing.contains($0) }).count == 1 else { return }
        let column = columns[columns.count - 2]
        guard column.count == previous.count else { return }
        var from = column.count - 1
        // Back to where a word begins; neither a closing mark first in the column nor an opening one left behind.
        while from > 0, !previous[from] || closing.contains(column[from]) || opening.contains(column[from - 1]) { from -= 1 }
        guard from >= 2, column.count - from <= 3 else { return }
        columns[columns.count - 1] = Array(column[from...]) + last
        columns[columns.count - 2] = Array(column[..<from])
    }

    private static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x3400 ... 0x9FFF).contains($0.value) || (0xF900 ... 0xFAFF).contains($0.value) }
    }

    /// Character offsets where a word begins. Without a tokenizer every character counts as a word start, which is
    /// the old behaviour: break anywhere.
    static func wordStarts(_ text: String) -> Set<Int> {
        #if canImport(NaturalLanguage)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(.simplifiedChinese)
        var starts = Set<Int>()
        tokenizer.enumerateTokens(in: text.startIndex ..< text.endIndex) { range, _ in
            starts.insert(text.distance(from: text.startIndex, to: range.lowerBound))
            return true
        }
        // Characters the tokenizer skipped (punctuation, spaces) may begin a column as far as words go.
        var covered = Set<Int>()
        tokenizer.enumerateTokens(in: text.startIndex ..< text.endIndex) { range, _ in
            let a = text.distance(from: text.startIndex, to: range.lowerBound)
            let b = text.distance(from: text.startIndex, to: range.upperBound)
            covered.formUnion(a ..< b)
            return true
        }
        return starts.union(Set(0 ..< text.count).subtracting(covered))
        #else
        return Set(0 ..< text.count)
        #endif
    }

    /// The largest size, in half-point steps, whose columns fit the width.
    var fittedSize: CGFloat {
        var candidate = size
        while candidate > minimumSize,
              CGFloat(Self.columns(text, size: candidate, height: height).count) * Self.columnWidth(candidate) > width {
            candidate -= 0.5
        }
        return candidate
    }

    /// Chinese and Japanese read top to bottom; other scripts (French, German, English…) would break into
    /// single letters, so they are set in ordinary lines inside the same box.
    static func readsVertically(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return true }
        let cjk = letters.filter { (0x3040 ... 0x30FF).contains($0.value) || (0x3400 ... 0x9FFF).contains($0.value)
            || (0xF900 ... 0xFAFF).contains($0.value) }
        return cjk.count * 2 >= letters.count
    }

    var body: some View {
        if Self.readsVertically(text) { columnsView } else {
            Text(text).font(Typeface.kai(size)).foregroundStyle(color)
                .lineSpacing(1)
                .minimumScaleFactor(minimumSize / size)
                .frame(width: width, height: height, alignment: .topLeading)
                .clipped()
        }
    }

    private var columnsView: some View {
        let fitted = fittedSize
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(Self.columns(text, size: fitted, height: height).enumerated().reversed()), id: \.offset) { _, column in
                VStack(spacing: fitted * 0.08) {
                    ForEach(Array(column.enumerated()), id: \.offset) { _, character in
                        Text(String(character)).font(Typeface.kai(fitted)).foregroundStyle(color)
                            .frame(height: fitted)
                    }
                }
                .frame(width: Self.columnWidth(fitted), alignment: .top)
            }
        }
        .frame(width: width, height: height, alignment: .topTrailing)
        .clipped()
    }
}

/// A postage stamp with perforated edges and a small crop of the picture.
struct PostageStamp: View {
    let art: UIImage
    var focus: CGPoint = CGPoint(x: 0.5, y: 0.5)

    var body: some View {
        ZStack {
            Perforated().fill(.white)
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            FilledImage(image: art, focus: focus).padding(5)
        }
    }

    /// A sheet's edge torn along its holes: half circles cut out of all four sides, evenly spaced.
    struct Perforated: Shape {
        func path(in rect: CGRect) -> Path {
            let radius: CGFloat = 1.5, step: CGFloat = 5
            var holes = Path()
            func hole(_ x: CGFloat, _ y: CGFloat) {
                holes.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            }
            let across = max(1, Int((rect.width / step).rounded())), down = max(1, Int((rect.height / step).rounded()))
            for index in 0 ..< across {
                let x = rect.minX + (CGFloat(index) + 0.5) * rect.width / CGFloat(across)
                hole(x, rect.minY)
                hole(x, rect.maxY)
            }
            for index in 0 ..< down {
                let y = rect.minY + (CGFloat(index) + 0.5) * rect.height / CGFloat(down)
                hole(rect.minX, y)
                hole(rect.maxX, y)
            }
            return Path(rect).subtracting(holes)
        }
    }
}

/// Red and blue diagonal stripes of an airmail envelope.
struct AirmailBorder: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.984, green: 0.973, blue: 0.949)))
            let red = Color(red: 0.784, green: 0.196, blue: 0.235), blue = Color(red: 0.137, green: 0.251, blue: 0.557)
            var offset: CGFloat = -size.height
            var index = 0
            while offset < size.width + size.height {
                var band = Path()
                band.move(to: CGPoint(x: offset, y: size.height))
                band.addLine(to: CGPoint(x: offset + size.height, y: 0))
                band.addLine(to: CGPoint(x: offset + size.height + 9, y: 0))
                band.addLine(to: CGPoint(x: offset + 9, y: size.height))
                band.closeSubpath()
                context.fill(band, with: .color(index % 2 == 0 ? red : blue))
                offset += 14
                index += 1
            }
        }
    }
}

/// Black paper corners holding the mounted photo.
struct PhotoCorners: View {
    var body: some View {
        ZStack {
            corner.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).offset(x: -3, y: -3)
            corner.rotationEffect(.degrees(180)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 3, y: 3)
        }
    }

    private var corner: some View {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 16, y: 0))
            path.addLine(to: CGPoint(x: 0, y: 16))
            path.closeSubpath()
        }
        .fill(Color(white: 0.16))
        .frame(width: 16, height: 16)
    }
}

/// Writing lines under a message.
struct RuledLines: View {
    let spacing: CGFloat
    let color: Color

    var body: some View {
        Canvas { context, size in
            var y = spacing - 0.5
            while y <= size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(color))
                y += spacing
            }
        }
    }
}

/// The tear line between ticket and stub, with half-moon notches at both ends.
struct Perforation: View {
    var body: some View {
        Canvas { context, size in
            var dash = Path()
            dash.move(to: CGPoint(x: 1, y: 0))
            dash.addLine(to: CGPoint(x: 1, y: size.height))
            context.stroke(dash, with: .color(Color(red: 0.353, green: 0.275, blue: 0.157).opacity(0.45)),
                           style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        .overlay(alignment: .top) { notch.offset(y: -8) }
        .overlay(alignment: .bottom) { notch.offset(y: 8) }
    }

    private var notch: some View {
        Circle().fill(Color(red: 0.106, green: 0.137, blue: 0.251)).frame(width: 16, height: 16).blendMode(.destinationOut)
    }
}

/// Fits a design-size front into whatever width it is given.
struct ScaledPostcard: View {
    let layout: PostcardLayout
    let content: PostcardContent
    var showsHint = false

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / PostcardFormat.size.width
            PostcardFront(layout: layout, content: content, showsHint: showsHint)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
    }
}
