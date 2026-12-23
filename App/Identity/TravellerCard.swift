import SwiftUI
import UIKit

/// The 街角旅人证: a postcard picture on top with a white postmark and a passing glint of foil, the round initial
/// stamp over the picture's edge, the nickname in Kai, the traveller number and the issue date.
struct TravellerCard: View {
    let nickname: String
    let number: String
    let issued: Date
    let picture: UIImage?
    /// Plays the foil glint now and then; off for the shared image.
    var animated = true
    /// The picture's height; the welcome page grows it to fill a tall screen.
    var pictureHeight: CGFloat = 196
    @State private var glint: CGFloat = -0.5

    var body: some View {
        VStack(spacing: 0) {
            pictureArea
            details
        }
        .background(Quiet.paper)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Quiet.ink.opacity(0.06), lineWidth: 1))
        .shadow(color: Quiet.ink.opacity(0.12), radius: 26, y: 14)
        .shadow(color: Quiet.ink.opacity(0.05), radius: 3, y: 1)
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: false).delay(0.6)) { glint = 1.5 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("traveller-card")
    }

    private var pictureArea: some View {
        ZStack(alignment: .topTrailing) {
            // The picture fills a fixed box without widening it: a tall box must not push the card past the screen.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: pictureHeight)
                .overlay {
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFill().quietPicture()
                    } else {
                        LinearGradient(colors: [Quiet.water, Quiet.land], startPoint: .top, endPoint: .bottom)
                    }
                }
                .clipped()
            .overlay {
                GeometryReader { proxy in
                    LinearGradient(colors: [.clear, .white.opacity(0.42), Quiet.cameraYellow.opacity(0.25), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width * 0.45)
                        .rotationEffect(.degrees(22))
                        .frame(height: proxy.size.height * 1.8)
                        .offset(x: proxy.size.width * glint - proxy.size.width * 0.2, y: -proxy.size.height * 0.4)
                        .blendMode(.screen)
                }
                .allowsHitTesting(false)
            }
            CardPostmark(date: issued)
                .padding(14)
        }
        .overlay(alignment: .bottomLeading) {
            InitialStamp(nickname: nickname, size: 58, tint: Quiet.postmark)
                .shadow(color: Quiet.ink.opacity(0.18), radius: 6, y: 3)
                .offset(x: 22, y: 29)
        }
    }

    private var name: some View {
        Text(verbatim: nickname.isEmpty ? " " : nickname)
            .font(Typeface.kai(26))
            .foregroundStyle(Quiet.ink)
            .lineLimit(1).minimumScaleFactor(0.6)
    }

    private var details: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                name
                Spacer(minLength: 8)
            }
            .padding(.leading, 96)
            .padding(.trailing, 20)
            .padding(.top, 12)

            HStack(spacing: 10) {
                Rectangle().fill(Quiet.rule).frame(height: 1)
                Image(systemName: "diamond").font(.system(size: 7)).foregroundStyle(Quiet.faint)
                Rectangle().fill(Quiet.rule).frame(height: 1)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            Eyebrow(text: "Traveller No.").padding(.top, 14)
            Text(verbatim: number)
                .font(Quiet.mono(25, weight: .light))
                .tracking(2)
                .foregroundStyle(Quiet.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.top, 6)
                .accessibilityIdentifier("traveller-number")

            HStack {
                Text(verbatim: PostcardFormat.dotted(issued))
                    .font(Quiet.mono(11))
                    .foregroundStyle(Quiet.secondary)
                Spacer()
                Text("愿你走过的街角都被记住")
                    .font(Typeface.kai(12))
                    .foregroundStyle(Quiet.secondary)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 18)
        }
    }
}

/// The white round postmark on the card's picture: STREET CORNER and the issue date.
private struct CardPostmark: View {
    let date: Date

    var body: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.92), lineWidth: 1.4)
            Circle().strokeBorder(.white.opacity(0.6), lineWidth: 0.6).padding(5)
            arc
            VStack(spacing: 2) {
                Text(verbatim: PostcardFormat.monthDay(date).replacingOccurrences(of: ".", with: "·"))
                    .font(Quiet.mono(12, weight: .medium))
                Rectangle().fill(.white.opacity(0.85)).frame(width: 34, height: 0.8)
                Text(verbatim: PostcardFormat.year(date)).font(.system(size: 7.5, weight: .semibold)).tracking(1.5)
            }
            .offset(y: 5)
            .foregroundStyle(.white)
        }
        .frame(width: 74, height: 74)
        .rotationEffect(.degrees(-9))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .accessibilityHidden(true)
    }

    /// STREET CORNER set along the inside of the ring, one letter at a time, so it can never cross it.
    private var arc: some View {
        let letters = Array("STREET CORNER")
        return ForEach(letters.indices, id: \.self) { index in
            Text(verbatim: String(letters[index]))
                .font(.system(size: 6.2, weight: .semibold))
                .foregroundStyle(.white)
                .offset(y: -25)
                .rotationEffect(.degrees((Double(index) - Double(letters.count - 1) / 2) * 14))
        }
    }
}
