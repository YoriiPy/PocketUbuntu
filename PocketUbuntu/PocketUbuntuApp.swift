import SwiftUI
import BackgroundTasks

@main
struct PocketUbuntuApp: App {
    @StateObject private var app = AppState()
    init() {
        BackgroundAgent.register { task in
            Task { @MainActor in
                // State is restored from disk inside AppState on launch;
                // schedule next window and finish. Queued work resumes in foreground.
                BackgroundAgent.schedule()
                task.setTaskCompleted(success: true)
            }
        }
    }
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(app).preferredColorScheme(.dark)
        }
    }
}
