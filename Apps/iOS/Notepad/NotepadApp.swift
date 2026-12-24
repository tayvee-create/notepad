import NotepadCore
import SwiftUI

@main struct NotepadApp: App {
    @StateObject private var notebook = Notebook()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(notebook)
                .environmentObject(notebook.notes)
        }
        .onChange(of: phase) { phase in
            switch phase {
            case .active: notebook.becameActive()
            case .inactive: notebook.keepDrafts()       // the app switcher: it could be swiped away from here
            case .background: notebook.wentToBackground()
            @unknown default: break
            }
        }
    }
}
