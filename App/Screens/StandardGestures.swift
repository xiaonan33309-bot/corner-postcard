import PhotosUI
import SwiftUI

/// A swipe from the left edge goes back, as on every iPhone screen with a back button at its top left. The strip that
/// catches it is as wide as the screen's margin, so it covers nothing that can be tapped.
struct SwipeBack: ViewModifier {
    var active = true
    let action: () -> Void

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if active {
                Color.clear
                    .frame(width: 14)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 8).onEnded { drag in
                        guard drag.translation.width > 70 || drag.predictedEndTranslation.width > 180,
                              abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        action()
                    })
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Takes the photo picked from the library and draws it. A photo that still has to come from iCloud can take a while:
/// a small panel says so meanwhile, and 取消 stops waiting.
struct PhotoImport: ViewModifier {
    @Binding var item: PhotosPickerItem?
    @EnvironmentObject private var model: AppModel
    @State private var work: Task<Void, Never>?
    @State private var waiting = false

    func body(content: Content) -> some View {
        content
            .onChange(of: item) { _, picked in
                guard let picked else { return }
                item = nil
                work?.cancel()
                work = Task { await fetch(picked) }
            }
            .onDisappear { work?.cancel() }
            .overlay {
                if waiting {
                    ZStack {
                        Color.black.opacity(0.35).ignoresSafeArea()
                        VStack(spacing: 16) {
                            ProgressView().controlSize(.large).tint(Quiet.dusk)
                            Text("正在从相册取照片…").font(Quiet.body(15)).foregroundStyle(Quiet.ink)
                            GhostButton(title: "取消") {
                                work?.cancel()
                                withAnimation(Motion.settle) { waiting = false }
                            }
                            .accessibilityIdentifier("import-cancel")
                        }
                        .padding(24)
                        .frame(maxWidth: 300)
                        .quietCard(radius: 22)
                    }
                    .environment(\.colorScheme, .light)
                    .transition(.fade)
                    .accessibilityAddTraits(.isModal)
                }
            }
    }

    private func fetch(_ picked: PhotosPickerItem) async {
        // A photo that is on the phone is there at once: the panel would only flash.
        let panel = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { withAnimation(Motion.settle) { waiting = true } }
        }
        defer { panel.cancel() }
        do {
            guard let data = try await picked.loadTransferable(type: Data.self) else { throw PhotoInput.InputError.unreadable }
            let photo = try await PhotoInput.imported(data)
            guard !Task.isCancelled else { return }
            panel.cancel()
            withAnimation(Motion.settle) { waiting = false }
            model.develop(photo.photo, at: photo.place, date: photo.date)
        } catch {
            guard !Task.isCancelled else { return }
            panel.cancel()
            withAnimation(Motion.settle) { waiting = false }
            model.report(error)
        }
    }
}
