import SwiftUI
import UserNotifications
import BackgroundTasks

// Tells you when a reply finishes or Codepad needs an answer while the app isn't on screen. iOS
// pauses apps shortly after they leave the screen: this one keeps listening for as long as iOS
// allows (about half a minute), then iOS wakes it now and then to check.
@MainActor enum Notices {
    static var away = false
    private static var hold: UIBackgroundTaskIdentifier = .invalid
    static let check = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first ?? ""

    static func askOnce() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TEST_BRIDGE"] != nil { return } // the system's question would cover the tests
        #endif
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
    static func finished(id: String, title: String, failed: Bool) { if away { post(id: id, title: title, body: failed ? "Ended with an error" : "Reply finished") } }
    static func waiting(id: String, title: String, agent: String) { if away { post(id: id + ":approve", title: title, body: "\(agent) is waiting for your approval", chat: id) } }
    private static func post(id: String, title: String, body: String, chat: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        c.userInfo = ["chat": chat ?? id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // Must run before the app finishes launching.
    static func register() {
        guard !check.isEmpty else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: check, using: .main) { task in
            MainActor.assumeIsolated {
                let job = Task { await look(); task.setTaskCompleted(success: true) }
                task.expirationHandler = { job.cancel() }
            }
        }
    }
    static func left() {
        away = true
        let s = Store.shared
        let busy = s.list.filter { $0.state != "idle" }.map(\.id)
        UserDefaults.standard.set(busy, forKey: "llm.busy")
        guard !busy.isEmpty else { s.pause(); return }
        hold = UIApplication.shared.beginBackgroundTask { drop() }
        plan()
    }
    static func back() { away = false; drop(resume: true) }
    private static func drop(resume: Bool = false) {
        if !resume {
            UserDefaults.standard.set(Store.shared.list.filter { $0.state != "idle" }.map(\.id), forKey: "llm.busy")
            Store.shared.pause()
        }
        if hold != .invalid { UIApplication.shared.endBackgroundTask(hold); hold = .invalid }
    }
    private static func plan() {
        guard !check.isEmpty else { return }
        let r = BGAppRefreshTaskRequest(identifier: check)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(r)
    }
    // Woken by iOS: did what was running finish?
    private static func look() async {
        let busy = UserDefaults.standard.stringArray(forKey: "llm.busy") ?? []
        guard !busy.isEmpty, let j = try? await Store.shared.api.json("/api/chats", timeout: 15, quiet: true) else { return }
        var still: [String] = []
        for c in j.list("chats").map(Summary.init) where busy.contains(c.id) {
            if c.waiting > 0 { waiting(id: c.id, title: c.title ?? "Codepad", agent: c.isTerminal ? "Note" : "Codepad") }
            if c.state == "idle", !c.goesOn { finished(id: c.id, title: c.title ?? "Wesley's Local LLM", failed: c.lastState == "error") } else { still.append(c.id) }
        }
        UserDefaults.standard.set(still, forKey: "llm.busy")
        if !still.isEmpty { plan() }
    }
}

// Opens the chat a tapped notification is about.
final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NoticeTaps()
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if let id = r.notification.request.content.userInfo["chat"] as? String { await Store.shared.open(id) }
    }
}
