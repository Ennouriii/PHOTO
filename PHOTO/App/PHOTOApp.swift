import SwiftUI

@main
struct PHOTOApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Help") {
                Button("Keyboard Shortcuts") { state.isKeyboardShortcutsPresented = true }
                    .keyboardShortcut("?", modifiers: [.command, .shift])
            }
        }
    }
}
