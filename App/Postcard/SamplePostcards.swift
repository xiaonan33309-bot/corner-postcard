import SwiftUI
import UIKit

/// Postcards shown on the home screen before anything has been taken, so a new person sees what the app makes.
/// They are never saved to the album.
struct SamplePostcard: Identifiable {
    let id: String
    let layout: PostcardLayout
    let message: String
    let place: String
    let date: Date
    let serial: Int

    /// The picture, decoded at a size that suits the home screen carousel.
    var art: UIImage? {
        guard let url = Bundle.main.url(forResource: id, withExtension: "jpg"),
              let data = try? Data(contentsOf: url),
              let image = try? PhotoInput.uprightImage(from: data, longEdge: 1536) else { return nil }
        return UIImage(cgImage: image)
    }

    func content(art: UIImage) -> PostcardContent {
        PostcardContent(art: art, lineArt: nil, message: message, place: place, date: date, serial: serial,
                        signatureName: "Yours", signatureImage: nil, showsSignature: true, showsDate: true, showsCode: false)
    }

    static let all: [SamplePostcard] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func day(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)) ?? Date()
        }
        return [
            SamplePostcard(id: "SampleAvenue", layout: .scenic,
                           message: String(localized: "路灯一盏盏亮了，想起你说过的那条街。"),
                           place: String(localized: "林荫道"), date: day(12, 14, 21, 6), serial: 6),
            SamplePostcard(id: "SampleHarbor", layout: .margin,
                           message: String(localized: "云都落进海湾里了。"),
                           place: String(localized: "海湾小镇"), date: day(12, 13, 10, 42), serial: 5),
            SamplePostcard(id: "SampleStation", layout: .instant,
                           message: String(localized: "午后的站台很安静，风从铁轨那头吹过来。"),
                           place: String(localized: "五号站台"), date: day(12, 12, 15, 20), serial: 4),
            SamplePostcard(id: "SampleToriiLake", layout: .airmail,
                           message: String(localized: "湖上有一座鸟居，风很轻。"),
                           place: String(localized: "湖边"), date: day(12, 10, 14, 30), serial: 3),
            SamplePostcard(id: "SampleShrinePath", layout: .ticket,
                           message: String(localized: "树荫一路铺到神社门口。"),
                           place: String(localized: "神社参道"), date: day(12, 8, 13, 20), serial: 2),
            SamplePostcard(id: "SampleLightBridge", layout: .fullBleed,
                           message: String(localized: "桥上的灯串亮了。"),
                           place: String(localized: "河边灯桥"), date: day(12, 6, 19, 40), serial: 1),
        ]
    }()
}
