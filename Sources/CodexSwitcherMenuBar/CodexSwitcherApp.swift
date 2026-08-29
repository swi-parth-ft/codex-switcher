import SwiftUI

@main
struct CodexSwitcherApp: App {
    @StateObject private var model = CodexSwitcherViewModel()

    var body: some Scene {
        MenuBarExtra("CX", systemImage: "key.2.on.ring") {
            MenuBarContentView(model: model)
                .task {
                    await model.refresh()
                }
        }
        .menuBarExtraStyle(.window)
    }
}
