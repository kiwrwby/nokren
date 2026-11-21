import UserNotifications

/// Completion feedback for jobs started outside the main window (Finder services, menu bar quick add).
enum Notifier {
    static let enabledKey = "notifiesOnBackground"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Requests provisional authorization: granted silently, no modal prompt. A regular prompt could
    /// appear while the app is backgrounded (a Finder service) and blocked quitting; with `.provisional`
    /// the system never asks, banners arrive quietly, and the user can promote them in System Settings.
    /// Everything here is async and never gates job scheduling, cleanup or termination.
    static func requestAuthorizationIfNeeded() {
        guard isEnabled else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .provisional])
        }
    }

    static func notify(title: String, body: String) {
        guard isEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // Many files converted at once stack into one group instead of one banner per image.
        content.threadIdentifier = "app.nokren.background"
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            // Denied means denied: jobs are unaffected, we just stay quiet.
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            try? await center.add(request)
        }
    }
}
