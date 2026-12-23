import SwiftUI
import UserNotifications

/// What the person is told while a model update runs in the background: once when the download is done and once when
/// the models are in use. A notification from the top of the screen, in the app and outside it; without permission for
/// those, a banner inside the app (UpdateBanner).
enum UpdateNotice: String, Equatable, Sendable {
    case downloaded, installed

    var title: String {
        switch self {
        case .downloaded: return String(localized: "新模型已下载")
        case .installed: return String(localized: "新模型已装好")
        }
    }

    func detail(inApp: Bool) -> String {
        switch self {
        case .downloaded:
            return inApp ? String(localized: "正在后台安装，可以照常使用。") : String(localized: "打开 App 后会在后台安装。")
        case .installed: return String(localized: "下一张照片起使用。")
        }
    }

    /// iOS asks the person only the first time.
    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// Hands the notice to iOS; false when the person does not allow notifications.
    func post(inApp: Bool) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized, settings.alertSetting == .enabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = detail(inApp: inApp)
        content.interruptionLevel = inApp ? .active : .passive
        // The same identifier for both: "installed" takes the place of "downloaded" in the list.
        let request = UNNotificationRequest(identifier: "model-update", content: content, trigger: nil)
        return (try? await center.add(request)) != nil
    }
}

/// The notice inside the app: comes down from the top, goes by itself, and can be pushed away.
struct UpdateBanner: View {
    let notice: UpdateNotice
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            QuietGlyph(systemImage: notice == .installed ? "checkmark" : "arrow.down", size: 14, plate: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: notice.title).font(Quiet.body(15, weight: .medium)).foregroundStyle(Quiet.ink)
                Text(verbatim: notice.detail(inApp: true)).font(Quiet.body(13)).foregroundStyle(Quiet.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(12)
        .quietCard(radius: 20)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: close)
        .gesture(DragGesture(minimumDistance: 8).onEnded { if $0.translation.height < 0 { close() } })
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("model-update-banner")
        .task(id: notice) {
            guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            close()
        }
    }
}
