@preconcurrency import UserNotifications

/// Design 010/03: a banner when an agent connects and one per read. Permission is asked on the first post.
@MainActor
final class AgentNotifier: NSObject, UNUserNotificationCenterDelegate {
    func connected(_ state: AgentState) {
        guard Prefs.bool(Prefs.notifyAgentConnect) else { return }
        post(state.title, "It can now open your recordings. Try /recorder:last.")
    }

    func read(_ read: AgentRead, title: String) {
        guard Prefs.bool(Prefs.notifyAgentRead) else { return }
        post("Claude read your recording", "“\(title)” — transcript and \(read.frames) key frames.")
    }

    /// Spec 015: plain text, 013's style.
    func guideSaved() {
        post("Guide saved", "In Claude Code: /recorder:guide last")
    }

    private func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            // Asks only the first time; later calls return the stored answer without a prompt.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    /// Show the banner even while a Recorder window is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}
