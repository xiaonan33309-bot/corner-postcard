import SwiftUI

/// Sharing a card: its words can still be changed here (a few lines, the place, and who it is from). From here the
/// card is shared, with the download code inside the postmark; closing keeps what was written.
struct ComposeSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var signature: SignatureStore
    let draft: PostcardDraft
    let layout: PostcardLayout
    let finish: (Bool) -> Void

    static let messageLimit = 60

    @State private var message = ""
    @State private var place = ""
    @State private var showsSignature = true
    @State private var showsDate = true
    @State private var showsCode = true
    @State private var drawing = false
    @State private var shareURL: URL?
    @State private var flying = false
    @State private var shareError: String?
    /// The place and message as the sheet opened, to tell what the person changed.
    @State private var initialPlace: String?
    @State private var initialMessage = ""
    /// The last message the app wrote for this card; the message counts as the person's own once it differs.
    @State private var autoMessage: String?
    @State private var rewriting = false
    @State private var sharing = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    ScaledPostcard(layout: layout, content: content, showsHint: true)
                        .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                        .rotation3DEffect(.degrees(flying ? -18 : 0), axis: (x: 1, y: 0, z: 0))
                        .offset(y: flying ? -420 : 0)
                        .scaleEffect(flying ? 0.6 : 1)
                        .opacity(flying ? 0 : 1)
                        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: content.message)

                    if showsWords {
                        field(title: "想说的话") {
                            VStack(alignment: .trailing, spacing: 6) {
                                TextField("写给收到的人，最多 60 字", text: $message, axis: .vertical)
                                    .font(Typeface.kaiScaled(17))
                                    .lineLimit(3 ... 5)
                                    .focused($focused)
                                    .accessibilityIdentifier("message")
                                HStack {
                                    if model.canWriteMessages {
                                        Button {
                                            Task { await rewrite() }
                                        } label: {
                                            Label(rewriting ? LocalizedStringKey("正在写…") : LocalizedStringKey("换一句"),
                                                  systemImage: "arrow.triangle.2.circlepath")
                                                .font(Typeface.kaiScaled(14))
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(rewriting)
                                        .accessibilityIdentifier("rewrite")
                                    }
                                    Spacer()
                                    if overLimit {
                                        Text("太长了，删几个字")
                                            .font(Typeface.kaiScaled(13, relativeTo: .caption))
                                            .foregroundStyle(Quiet.postmark)
                                            .lineLimit(1).minimumScaleFactor(0.7)
                                            .accessibilityIdentifier("too-long")
                                    }
                                    Text("\(message.count)/\(Self.messageLimit)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(overLimit ? Quiet.postmark : Color.secondary)
                                }
                            }
                        }
                    } else {
                        Text("纯画面只放画和邮戳，不带文字、签名和日期。换成别的版式就能写字。")
                            .font(Typeface.kaiScaled(14))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityIdentifier("no-words-note")
                    }

                    field(title: "地点") {
                        TextField("这是哪里（可以不填）", text: $place)
                            .font(Typeface.kaiScaled(16))
                            .accessibilityIdentifier("place-field")
                    }

                    if showsWords {
                        field(title: "署名") {
                            HStack {
                                TextField("你的名字", text: $signature.name)
                                    .font(Typeface.kaiScaled(16))
                                Button {
                                    drawing = true
                                } label: {
                                    Label(signature.drawn == nil ? LocalizedStringKey("手写签名") : LocalizedStringKey("重写签名"), systemImage: "signature")
                                        .font(Typeface.kaiScaled(14))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    VStack(spacing: 0) {
                        if showsWords {
                            Toggle("带上签名", isOn: $showsSignature)
                            Divider().padding(.vertical, 10)
                            Toggle("带上日期", isOn: $showsDate)
                            Divider().padding(.vertical, 10)
                        }
                        Toggle("分享时邮戳里带下载码", isOn: $showsCode)
                    }
                    .font(Typeface.kaiScaled(16))
                    .padding(16)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            // What the sheet was opened for stays in sight; while typing it makes room for the keyboard.
            .safeAreaInset(edge: .bottom, spacing: 0) { if !focused { shareBar } }
            .navigationTitle(Text("分享明信片"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button { hideKeyboard() } label: { Image(systemName: "keyboard.chevron.compact.down") }
                        .accessibilityLabel(Text("收起键盘"))
                }
                ToolbarItem(placement: .cancellationAction) {
                    // What was written is kept either way, so this is 完成, not 取消.
                    Button("完成") { finish(false) }
                        .disabled(overLimit)
                        .accessibilityIdentifier("compose-done")
                }
            }
            .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { if $0 == nil { shareURL = nil } })) { item in
                ShareSheet(items: [item.url]) { completed in
                    shareURL = nil
                    if completed {
                        withAnimation(.easeIn(duration: 0.45)) { flying = true }
                        Task {
                            try? await Task.sleep(for: .milliseconds(480))
                            finish(true)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .alert(Text("没能生成分享图"), isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
                Button("好") {}
            } message: {
                Text(shareError ?? "")
            }
            .sheet(isPresented: $drawing) {
                SignaturePad { image in
                    signature.setDrawn(image)
                    drawing = false
                }
            }
        }
        // Nothing is cut off behind the person's back: a message that is too long keeps the sheet open.
        .interactiveDismissDisabled(overLimit)
        .environment(\.colorScheme, .light)
        .onDisappear { keepWriting() }
        .onAppear {
            guard initialPlace == nil else { return }
            model.settle(draft.card)
            message = draft.card.message
            initialMessage = draft.card.message
            autoMessage = draft.card.messageSource == .auto ? draft.card.message : nil
            place = draft.card.place
            initialPlace = draft.card.place
            showsSignature = draft.card.showsSignature
            showsDate = draft.card.showsDate
        }
    }

    private var shareBar: some View {
        DuskButton(title: "分享", systemImage: "square.and.arrow.up", enabled: !overLimit && !sharing) {
            Task {
                sharing = true
                await share()
                sharing = false
            }
        }
        .accessibilityIdentifier("share")
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var overLimit: Bool { message.count > Self.messageLimit }

    /// The picture-only front carries no message, signature or date.
    private var showsWords: Bool { layout != .fullBleed }

    private var content: PostcardContent {
        var value = model.content(for: draft, showsCode: showsCode)
        value.message = message
        value.place = place
        value.showsSignature = showsSignature
        value.showsDate = showsDate
        value.signatureName = signature.name
        value.signatureImage = signature.drawn
        return value
    }

    private func field<Content: View>(title: LocalizedStringKey, @ViewBuilder _ body: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Typeface.kaiScaled(13, relativeTo: .caption)).foregroundStyle(.secondary)
            body()
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    /// What was written stays with the check-in, also when the sheet is closed without sharing.
    private func keepWriting() {
        // Start from the saved card: its place may have been looked up while the sheet was open.
        let saved = model.store.cards.first(where: { $0.id == draft.card.id }) ?? draft.card
        var card = saved
        let text = String(message.prefix(Self.messageLimit))
        if text != initialMessage || text != saved.message {
            card.message = text
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                card.messageSource = nil
            } else {
                card.messageSource = text == autoMessage ? .auto : .manual
            }
        }
        // Only a place the person changed here replaces the saved one (which may have been named meanwhile).
        if let initialPlace, place != initialPlace {
            card.place = place
            card.placeSource = .manual
        }
        card.showsSignature = showsSignature
        card.showsDate = showsDate
        card.layout = layout
        guard card != saved else { return }
        model.update(card)
    }

    /// Another default message from the message model, which replaces what is in the field.
    private func rewrite() async {
        rewriting = true
        defer { rewriting = false }
        let before = message
        guard let text = await model.anotherMessage(for: draft.card, art: draft.art) else { return }
        // Typing while it was writing wins: the new sentence only replaces text that was left as it was.
        guard message == before else { return }
        autoMessage = text
        withAnimation(Motion.settle) { message = text }
    }

    private func share() async {
        focused = false
        keepWriting()
        guard let image = PostcardExporter.image(layout: layout, content: content) else {
            shareError = String(localized: "请稍后再试一次。")
            return
        }
        do {
            shareURL = try await PostcardExporter.shareFile(image, serial: draft.card.serial)
        } catch {
            shareError = error.localizedDescription
        }
    }

    private struct ShareItem: Identifiable {
        let url: URL
        var id: URL { url }
    }
}
