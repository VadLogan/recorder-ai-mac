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

    /// 021: clicking a run's notification opens the run.
    var onOpen: (String) -> Void = { _ in }

    /// Clicks are told only to a delegate that is there at launch.
    func listen() { UNUserNotificationCenter.current().delegate = self }

    /// Claude needs the user, or finished, while the window isn't in front.
    func run(_ state: RunState, item: String, title: String, project: String) {
        post(state == .needsInput ? "Claude needs your input" : "Claude is done", "“\(title)” in \(project)", item: item)
    }

    private func post(_ title: String, _ body: String, item: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let item { content.userInfo = [Self.itemKey: item] }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            // Asks only the first time; later calls return the stored answer without a prompt.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    private nonisolated static let itemKey = "item"

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let item = response.notification.request.content.userInfo[Self.itemKey] as? String else { return }
        await MainActor.run { onOpen(item) }
    }

    /// Show the banner even while a Recorder window is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}
