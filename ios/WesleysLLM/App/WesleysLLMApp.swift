import SwiftUI
import UserNotifications

@main struct WesleysLLMApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var store = Store.shared
    @State private var started = false
    @State private var wasAway = false
    init() {
        Notices.register()
        UNUserNotificationCenter.current().delegate = NoticeTaps.shared
    }
    var body: some Scene {
        WindowGroup {
            RootView().environment(store).environment(\.openURL, .files)
                .preferredColorScheme(store.theme == "light" ? .light : store.theme == "dark" ? .dark : nil)
                .tint(C.accent)
                .task { if !started { started = true; await store.connect() } }
                .onOpenURL { store.take(link: $0) }
        }
        .onChange(of: phase) { _, p in
            if p == .background { wasAway = true; Notices.left() }
            if p == .active { store.readOpen() }
            if p == .active, wasAway { wasAway = false; Notices.back(); store.resume() }
        }
    }
}
