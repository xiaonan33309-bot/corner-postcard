import SwiftUI
import UIKit

/// The first time the app opens: pick a nickname and take the 街角旅人证 with its number. Asked once; the card is
/// kept in the Keychain and iCloud, and the nickname can be changed later in 我的.
struct WelcomeScreen: View {
    @EnvironmentObject private var travellers: TravellerStore
    @EnvironmentObject private var map: SharedMapModel
    @State private var nickname = ""
    @State private var picture: UIImage?
    @State private var issuing = false
    @FocusState private var typing: Bool
    private let issued = Date()

    private var chinese: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

    private var problem: TravellerName.Problem? { TravellerName.problem(with: nickname) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "Welcome")
                        Text("领一张街角旅人证")
                            .font(Quiet.title(27))
                            .foregroundStyle(Quiet.ink)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 18)

                TravellerCard(nickname: TravellerName.cleaned(nickname), number: TravellerNumber.formatted(travellers.proposedCode),
                              issued: issued, picture: picture,
                              pictureHeight: min(330, max(196, WindowSize.height - 545)))
                    .padding(.top, 22)

                nameField.padding(.top, 28)

                if problem == .blocked || problem == .tooLong {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(Quiet.postmark)
                        .padding(.top, 8)
                        .accessibilityLabel(Text("这个昵称不能用"))
                        .accessibilityIdentifier("nickname-problem")
                }

                DuskButton(title: "领取旅人证，开始", trailingArrow: true, enabled: problem == nil && !issuing, busy: issuing) {
                    Task { await issue() }
                }
                .padding(.top, 22)
                .accessibilityIdentifier("welcome-start")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Quiet.mist.ignoresSafeArea())
        .task { await loadPicture() }
    }

    private var nameField: some View {
        HStack(spacing: 10) {
            TextField(text: $nickname) { Text("你的昵称") }
                .font(Typeface.kai(19))
                .foregroundStyle(Quiet.ink)
                .focused($typing)
                .submitLabel(.done)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .accessibilityIdentifier("nickname")
                .onChange(of: nickname) { _, value in
                    let oneLine = value.replacingOccurrences(of: "\n", with: "")
                    if oneLine.count > TravellerName.maxLength + 4 { nickname = String(oneLine.prefix(TravellerName.maxLength + 4)) }
                }
            Text(verbatim: "\(TravellerName.cleaned(nickname).count)/\(TravellerName.maxLength)")
                .font(Quiet.mono(11))
                .foregroundStyle(problem == .tooLong ? Quiet.postmark : Quiet.faint)
                .monospacedDigit()
            Button {
                var generator = SystemRandomNumberGenerator()
                withAnimation(Motion.press) {
                    nickname = TravellerName.random(chinese: chinese, avoiding: nickname, using: &generator)
                }
            } label: {
                Image(systemName: "dice")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(Quiet.dusk)
                    .frame(width: 40, height: 40)
                    .background(Quiet.mist, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(Text("随机昵称"))
            .accessibilityIdentifier("nickname-dice")
            .sensoryFeedback(.selection, trigger: nickname)
        }
        .padding(.leading, 18).padding(.trailing, 7)
        .frame(minHeight: 56)
        .quietCard(radius: 18)
    }

    private func issue() async {
        guard problem == nil else { return }
        issuing = true
        defer { issuing = false }
        // A number someone else already holds is drawn again (rare: 650 billion numbers).
        for _ in 0 ..< 4 {
            guard await isTaken(travellers.proposedCode) else { break }
            travellers.redrawCode()
        }
        typing = false
        // The number is claimed on the map by the root screen, now or whenever the phone is online.
        withAnimation(Motion.reveal) { travellers.issue(nickname: nickname) }
    }

    /// Asks the map, but for no more than four seconds: a slow connection must not hold up the first launch.
    private func isTaken(_ code: String) async -> Bool {
        let service = map.service
        return await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            Task { answer.give(await service.isTaken(code: code)) }
            Task {
                try? await Task.sleep(for: .seconds(4))
                answer.give(false)
            }
        }
    }

    @MainActor private final class FirstAnswer {
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func give(_ value: Bool) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    /// A sample postcard picture until the person has taken their own.
    private func loadPicture() async {
        guard picture == nil, let sample = SamplePostcard.all.randomElement() else { return }
        picture = await Task.detached(priority: .userInitiated) { sample.art }.value
    }
}
