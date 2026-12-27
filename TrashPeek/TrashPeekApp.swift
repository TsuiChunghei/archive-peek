import SwiftUI
import TrashCore

@main
struct TrashPeekApp: App {

    @StateObject private var store = TrashStore()

    var body: some Scene {
        WindowGroup("TrashPeek") {
            TrashPeekView(store: store)
                .frame(minWidth: 980, minHeight: 620)
                .task { await store.reload() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button {
                    Task { await store.reload() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
