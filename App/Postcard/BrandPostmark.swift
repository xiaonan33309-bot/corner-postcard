import SwiftUI

/// The app's own postmark, drawn in a 120 x 120 design box:
/// - a 24-hour ring of ticks with the sun or moon where it stood when the photo was taken;
/// - the place along the top arc and 街角明信片 · No.N along the bottom;
/// - a line drawing of the picture in the middle;
/// - a street-sign plate with the date;
/// - on shared images only, a square "corner window" with the download code.
struct BrandPostmark: View {
    let ink: Color
    let date: Date
    let place: String
    let serial: Int
    var lineArt: UIImage?
    var showsCode = false
    /// Colour behind the code. Paper for printed fronts; white over the bare picture.
    var codeBackground: Color = Palette.paper
    var codeForeground: Color? = nil
    /// Which layer to draw. Printed fronts draw the ink with a multiply blend and the code window on top of it
    /// unblended, so the code keeps its contrast over dark pictures.
    var part: Part = .all

    enum Part { case all, mark, code }

    private static let code = PostmarkArt.downloadCode()

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 120
            context.scaleBy(x: unit, y: unit)
            let center = CGPoint(x: 60, y: 60)
            let shading = GraphicsContext.Shading.color(ink)

            if part != .code {
                // Rings.
                context.stroke(Path(ellipseIn: CGRect(x: 3, y: 3, width: 114, height: 114)), with: shading, lineWidth: 1.6)
                context.stroke(Path(ellipseIn: CGRect(x: 23.5, y: 23.5, width: 73, height: 73)), with: shading, lineWidth: 1)

                // 24-hour ticks, longer every six hours.
                for hour in 0 ..< 24 {
                    let angle = Self.angle(hour: Double(hour))
                    let long = hour % 6 == 0
                    var tick = Path()
                    tick.move(to: point(center, radius: long ? 49 : 51, angle: angle))
                    tick.addLine(to: point(center, radius: 54.5, angle: angle))
                    context.stroke(tick, with: shading, lineWidth: long ? 1.3 : 0.8)
                }

                // Sun or moon at the capture time.
                let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                let hour = Double(components.hour ?? 12) + Double(components.minute ?? 0) / 60
                let body = point(center, radius: 44.5, angle: Self.angle(hour: hour))
                if (6.0 ..< 18.0).contains(hour) {
                    context.fill(Path(ellipseIn: CGRect(x: body.x - 3, y: body.y - 3, width: 6, height: 6)), with: shading)
                    for ray in 0 ..< 8 {
                        let a = Double(ray) * .pi / 4
                        var line = Path()
                        line.move(to: point(body, radius: 4.4, angle: a))
                        line.addLine(to: point(body, radius: 6, angle: a))
                        context.stroke(line, with: shading, lineWidth: 0.8)
                    }
                } else {
                    var moon = Path(ellipseIn: CGRect(x: body.x - 3.4, y: body.y - 3.4, width: 6.8, height: 6.8))
                    moon = moon.subtracting(Path(ellipseIn: CGRect(x: body.x - 1.6, y: body.y - 4.4, width: 6.8, height: 6.8)))
                    context.fill(moon, with: shading)
                }

                // Arc lettering.
                drawArc(context, text: place, radius: 41.5, top: true, size: 7.6)
                drawArc(context, text: String(localized: "街角明信片") + " · No." + String(serial), radius: 41.5, top: false, size: 6.4)

                // Line drawing in the middle.
                if let lineArt {
                    var inner = context
                    inner.clip(to: Path(ellipseIn: CGRect(x: 25, y: 25, width: 70, height: 70)))
                    var resolved = inner.resolve(Image(uiImage: lineArt).renderingMode(.template))
                    resolved.shading = shading
                    inner.opacity = 0.9
                    inner.draw(resolved, in: CGRect(x: 25, y: 25, width: 70, height: 70))
                }

                // Street-sign date plate.
                let plate = CGRect(x: 33, y: 76, width: 54, height: 12)
                context.fill(Path(roundedRect: plate, cornerRadius: 1.5), with: shading)
                let label = Text(PostcardFormat.dotted(date))
                    .font(Typeface.numerals(8.6))
                    .tracking(0.6)
                    .foregroundColor(codeBackground == .white && ink == .white ? Palette.navy : Palette.paper)
                context.draw(label, at: CGPoint(x: plate.midX, y: plate.midY + 0.3))
            }
            // Corner window with the download code.
            if part != .mark, showsCode, let code = Self.code {
                let side: CGFloat = 36
                let x0: CGFloat = 42, y0: CGFloat = 33
                var window = Path()
                window.move(to: CGPoint(x: x0, y: y0))
                window.addLine(to: CGPoint(x: x0 + side, y: y0))
                window.addLine(to: CGPoint(x: x0 + side, y: y0 + side - 7))
                window.addLine(to: CGPoint(x: x0 + side + 5, y: y0 + side - 7))
                window.addLine(to: CGPoint(x: x0 + side + 5, y: y0 + side + 5))
                window.addLine(to: CGPoint(x: x0 + side - 7, y: y0 + side + 5))
                window.addLine(to: CGPoint(x: x0 + side - 7, y: y0 + side))
                window.addLine(to: CGPoint(x: x0, y: y0 + side))
                window.closeSubpath()
                context.fill(window, with: .color(codeBackground))
                context.stroke(window, with: shading, lineWidth: 0.9)
                let crisp = context
                var modules = crisp.resolve(Image(uiImage: code).interpolation(.none).renderingMode(.template))
                modules.shading = .color(codeForeground ?? ink)
                crisp.draw(modules, in: CGRect(x: x0 + 1.6, y: y0 + 1.6, width: side - 3.2, height: side - 3.2))
            }

        }
        .compositingGroup()
        .opacity(part == .code ? 1 : 0.92)
        .accessibilityElement()
        .accessibilityLabel(Text("街角明信片邮戳"))
    }

    /// Hour 0 points down, hour 12 points up, running clockwise like a 24-hour dial.
    static func angle(hour: Double) -> Double { (hour - 12) / 24 * 2 * .pi - .pi / 2 }

    private func point(_ center: CGPoint, radius: CGFloat, angle: Double) -> CGPoint {
        CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
    }

    private func drawArc(_ context: GraphicsContext, text: String, radius: CGFloat, top: Bool, size: CGFloat) {
        let characters = Array(text)
        guard !characters.isEmpty else { return }
        let step = min(Double(size * 1.18 / radius), 2.4 / Double(max(characters.count - 1, 1)))
        let total = step * Double(characters.count - 1)
        for (index, character) in characters.enumerated() {
            let angle = top ? -.pi / 2 - total / 2 + Double(index) * step
                            : .pi / 2 + total / 2 - Double(index) * step
            var glyph = context
            glyph.translateBy(x: 60 + radius * CGFloat(cos(angle)), y: 60 + radius * CGFloat(sin(angle)))
            glyph.rotate(by: .radians(top ? angle + .pi / 2 : angle - .pi / 2))
            // A long place is set smaller instead of running into itself.
            let fitted = min(size, CGFloat(step) * radius * (character.isASCII ? 2 : 1))
            let letter = Text(String(character))
                .font(character.isASCII ? Typeface.numerals(fitted) : Typeface.kai(fitted))
                .foregroundColor(ink)
            glyph.draw(letter, at: .zero)
        }
    }
}
