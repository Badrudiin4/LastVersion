import Foundation
import Observation
import UserNotifications
import ReaderRuntime

/// User-facing download preferences, persisted as JSON. Changes are pushed to the DownloadManager.
@Observable
final class DownloadSettingsStore {
    var settings: DownloadSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "downloads.settings") }
            onChange?(settings)
            if settings.notifyWhenDone && !oldValue.notifyWhenDone { DownloadNotifier.requestPermission() }
        }
    }
    @ObservationIgnored var onChange: ((DownloadSettings) -> Void)?

    init() {
        settings = UserDefaults.standard.data(forKey: "downloads.settings")
            .flatMap { try? JSONDecoder().decode(DownloadSettings.self, from: $0) } ?? DownloadSettings()
    }
}

enum DownloadNotifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(count: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Downloads finished"
        content.body = "\(count) chapter\(count == 1 ? "" : "s") ready to read offline."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
