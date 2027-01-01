import SwiftUI

/// The six fronts. Each comes from a classic printed form, never an invented one.
enum PostcardLayout: String, Codable, CaseIterable, Identifiable {
    /// Japan Post 風景印 cards: photo on the left, vertical message on the right.
    case scenic
    /// Tokyo TDC style white margin: inset photo, a large italic date and a thin rule.
    case margin
    /// Instant wide film: the message on the bottom margin.
    case instant
    /// Par avion airmail border with photo corners.
    case airmail
    /// A railway hard ticket with a perforated stub.
    case ticket
    /// The anime picture alone, edge to edge.
    case fullBleed

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .scenic: return "风景印"
        case .margin: return "留白"
        case .instant: return "拍立得"
        case .airmail: return "航空信"
        case .ticket: return "车票"
        case .fullBleed: return "纯画面"
        }
    }

    var titleResource: LocalizedStringResource {
        switch self {
        case .scenic: return "风景印"
        case .margin: return "留白"
        case .instant: return "拍立得"
        case .airmail: return "航空信"
        case .ticket: return "车票"
        case .fullBleed: return "纯画面"
        }
    }

    /// The size of the picture's window on this front, in points.
    var window: CGSize {
        switch self {
        case .scenic: return CGSize(width: 186, height: 201)
        case .margin: return CGSize(width: 300, height: 132)
        case .instant: return CGSize(width: 304, height: 150)
        case .airmail: return CGSize(width: 158, height: 116)
        case .ticket: return CGSize(width: 220, height: 126)
        case .fullBleed: return PostcardFormat.size
        }
    }

    /// Postmark ink for this front.
    var ink: Color {
        switch self {
        case .scenic: return Palette.postRed
        case .margin, .instant, .airmail: return Palette.postBlue
        case .ticket: return Palette.ticketRed
        case .fullBleed: return .white
        }
    }
}

/// One check-in: the anime picture plus what was written on it.
struct Postcard: Codable, Identifiable, Hashable {
    var id = UUID()
    /// Running number shown on the postmark and the ticket stub.
    var serial: Int
    var created: Date
    var layout: PostcardLayout = .scenic
    var message = ""
    var place = ""
    var showsSignature = true
    var showsDate = true
    /// File name of the anime picture inside the store directory.
    var artFile: String
    /// File name of the original camera photo, as the camera saved it (full size, before AI 构图's window), for
    /// "存原图". Nil for imported photos, which are already in the library, and for cards made before it was kept.
    var photoFile: String?
    /// AI 构图's contrast and colour when the photo was taken; 存调色照片 gives them to the camera's photo. Nil: none.
    var look: ToneLook?
    /// Where the photo was taken, when location was allowed (or the imported photo carried it).
    var location: GeoPoint?
    /// Who wrote `place`. Cards saved before 2.1 have none: treat them as written by hand.
    var placeSource: PlaceSource?
    /// The looked-up name has city, district and street. Cards from before 2.9 have only the last of them.
    var placeDetailed: Bool?
    /// Who wrote `message`: the message model or the person. Cards saved before this field have none: treat them as
    /// written by hand.
    var messageSource: PlaceSource?
    /// Which part of the picture the fronts show: the point kept in the middle of each picture window, from 0 to 1
    /// across and down. While it is the suggested one, or nil, each front finds its own (`PictureFocus`).
    var focus: FocusPoint?
    /// Where the app found the subject when the card was made, for "AI 推荐".
    var suggestedFocus: FocusPoint?
    /// The faces in the picture, so the postmark keeps off them. Nil: not looked for yet. Not part of `mapStamp`:
    /// finding them is not a change of the person's.
    var faces: [FaceBox]?

    /// Every file of this card inside the store directory.
    var files: [String] { [artFile] + (photoFile.map { [$0] } ?? []) }

    /// The part of the picture the person chose, the middle or one moved by hand. Nil: every front finds its own.
    var chosenFocus: FocusPoint? { focus == suggestedFocus ? nil : focus }

    /// What the fronts go by when the person has not chosen.
    var scene: PictureFocus.Scene {
        // Not `suggestedFocus`: one found after the card was shared is offered, but does not change the card.
        PictureFocus.Scene(subject: focus?.point, faces: (faces ?? []).map(\.rect), framed: look != nil)
    }

    /// Everything a shared copy of this card shows; it changes when the card on the map is out of date.
    var mapStamp: String {
        let middle = focus ?? .middle
        return [message, place, layout.rawValue, showsSignature ? "s" : "", showsDate ? "d" : "",
                String(format: "%.3f,%.3f", middle.x, middle.y)].joined(separator: "\u{1F}")
    }

    /// Whether a copy put up with this stamp shows something the person has changed since. A place name that the app
    /// looked up, or filled in more fully later, is not their change: it never asks them to update the map.
    func differs(fromMapStamp stamp: String) -> Bool {
        var old = stamp.components(separatedBy: "\u{1F}"), new = mapStamp.components(separatedBy: "\u{1F}")
        if placeSource == .auto, old.count == new.count, old.count > 1 {
            old.remove(at: 1)
            new.remove(at: 1)
        }
        return old != new
    }

    /// The person wrote (or changed) the words on this card themselves.
    var hasOwnMessage: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && messageSource != .auto
    }

    /// A name, or a fuller one than an older version gave it, can still be looked up for this card once the phone is
    /// online. What the person wrote is never touched.
    var awaitsPlaceName: Bool {
        guard location != nil, placeSource != .manual else { return false }
        if place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return placeSource == .auto && placeDetailed != true
    }
}

/// A point of a picture, 0 to 1 across and down from the top left.
struct FocusPoint: Codable, Hashable {
    var x: Double
    var y: Double

    static let middle = FocusPoint(x: 0.5, y: 0.5)

    init(x: Double, y: Double) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
    }

    init(_ point: CGPoint) { self.init(x: Double(point.x), y: Double(point.y)) }

    var point: CGPoint { CGPoint(x: x, y: y) }
}

/// A face in a picture, 0 to 1 across and down from the top left.
struct FaceBox: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    /// From a box of Vision's, which counts y from the bottom.
    init(vision box: CGRect) {
        x = Double(box.minX)
        y = Double(1 - box.maxY)
        width = Double(box.width)
        height = Double(box.height)
    }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// A coordinate, kept as plain numbers so the index stays readable JSON.
struct GeoPoint: Codable, Hashable {
    var latitude: Double
    var longitude: Double
}

/// Who wrote a piece of text on a card.
enum PlaceSource: String, Codable {
    /// Looked up from the coordinate with Apple's geocoder, or written by the message model.
    case auto
    /// Typed by the person.
    case manual
}

/// Everything a front needs to draw itself.
struct PostcardContent {
    var art: UIImage
    var lineArt: UIImage?
    var message: String
    var place: String
    var date: Date
    var serial: Int
    var signatureName: String
    var signatureImage: UIImage?
    var showsSignature: Bool
    var showsDate: Bool
    /// The App Store code inside the postmark appears only on shared images.
    var showsCode: Bool
    /// The point of the picture the person chose for the middle of each picture window. Nil: each front finds its own.
    var focus: CGPoint?
    /// The faces and the subject of the picture.
    var scene = PictureFocus.Scene()

    /// The point of the picture that goes to the middle of a picture window of this size.
    func focus(in window: CGSize) -> CGPoint { focus ?? PictureFocus.point(for: window, image: art.size, scene: scene) }

    var placeText: String {
        let trimmed = place.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "街角") : trimmed
    }
}

enum PostcardFormat {
    static let size = CGSize(width: 332, height: 221)
    /// Shared images are 2400 pixels wide so the postmark's code still scans after messaging apps recompress them.
    static let exportWidth: CGFloat = 2400

    static func dotted(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d.%02d.%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func monthDay(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return String(format: "%02d.%02d", parts.month ?? 0, parts.day ?? 0)
    }

    static func clock(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static func year(_ date: Date) -> String {
        String(Calendar(identifier: .gregorian).component(.year, from: date))
    }

    static func chineseDay(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return chineseNumber(parts.month ?? 1) + "月" + chineseNumber(parts.day ?? 1) + "日"
    }

    static func englishDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func chineseNumber(_ value: Int) -> String {
        let digits = ["〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        switch value {
        case 0 ..< 10: return digits[value]
        case 10: return "十"
        case 11 ..< 20: return "十" + digits[value - 10]
        case 20 ..< 100: return digits[value / 10] + "十" + (value % 10 == 0 ? "" : digits[value % 10])
        default: return String(value)
        }
    }

    static func serial(_ value: Int, digits: Int = 3) -> String {
        String(format: "%0\(digits)d", value)
    }
}
