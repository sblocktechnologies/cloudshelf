import UIKit
import UserNotifications

/// A local notification when a game or a complete book finishes or fails downloading while the app
/// is not on screen. Android shows an ongoing notification during these two downloads
/// (`GameDownloadWorker`, `BookDownloadWorker`); iOS transfers in the background without one, so
/// the result is what there is to tell. Comics and music post nothing, as on Android.
final class DownloadNotifications {
    static let shared = DownloadNotifications()

    /// The text of one notification.
    nonisolated struct Notice: Equatable, Sendable {
        var title: String
        var body: String
        /// Android's channel ID, used to group the notifications.
        var thread: String
    }

    /// Nil for the media that post nothing.
    nonisolated static func notice(medium: DownloadMedium, itemTitle: String, error: String?) -> Notice? {
        switch (medium, error) {
        case (.game, nil): Notice(title: "Game downloaded", body: itemTitle, thread: "game-downloads")
        case (.game, let error?): Notice(title: "Game download failed", body: "\(itemTitle): \(error)", thread: "game-downloads")
        case (.book, nil): Notice(title: "Complete book downloaded", body: itemTitle, thread: "cloudshelf-offline-books")
        case (.book, let error?): Notice(title: "Book download failed", body: "\(itemTitle): \(error)", thread: "cloudshelf-offline-books")
        default: nil
        }
    }

    /// Follows the store's downloads. Call once.
    func attach(_ offline: OfflineStore) {
        offline.onUserEnqueue = { [weak self] medium in self?.askIfNeeded(for: medium) }
        offline.onFinished = { [weak self] item, medium, error in self?.finished(item, medium: medium, error: error) }
    }

    /// Asks for permission the first time a download that can notify is started, never at launch.
    private func askIfNeeded(for medium: DownloadMedium) {
        guard Self.notice(medium: medium, itemTitle: "", error: nil) != nil, !CloudShelfApp.isHostingTests, !LaunchArguments.isUITest else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert])
        }
    }

    private func finished(_ item: MediaItem, medium: DownloadMedium, error: String?) {
        guard let notice = Self.notice(medium: medium, itemTitle: item.title, error: error),
              UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.threadIdentifier = notice.thread
        // One notification per item: a retry that then succeeds replaces the failure.
        let request = UNNotificationRequest(identifier: "download-\(item.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
