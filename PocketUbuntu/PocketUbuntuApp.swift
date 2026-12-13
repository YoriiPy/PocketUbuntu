import SwiftUI

@main
struct PocketUbuntuApp: App {
    var body: some Scene {
        WindowGroup {
            TerminalView()
                .preferredColorScheme(.dark)
        }
    }
}
