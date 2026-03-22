import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @ObservedObject var model: CodexSwitcherViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Codex Switcher")
                .font(.headline)

            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.profiles.isEmpty {
                Text("No profiles found in ~/.codex-profiles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.profiles, id: \.name) { profile in
                    Button {
                        model.switchToProfile(profile.name)
                    } label: {
                        HStack {
                            Text(profile.name.capitalized)
                            Spacer()
                            if model.activeProfileName == profile.name {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .disabled(model.isSwitching)
                }
            }

            Divider()

            Button("Refresh") {
                Task {
                    await model.refresh()
                }
            }
            .disabled(model.isSwitching)

            Button("Open Profiles Folder") {
                NSWorkspace.shared.open(model.profileManager.profilesRootURL)
            }

            Button("Relaunch Current") {
                model.relaunchCurrent()
            }
            .disabled(model.activeProfileName == nil || model.isSwitching)

            Button(model.launchAtLoginEnabled ? "Disable Launch at Login" : "Enable Launch at Login") {
                model.toggleLaunchAtLogin()
            }

            if let lastError = model.lastError {
                Divider()
                Text(lastError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
    }

    private var summary: String {
        if let active = model.activeProfileName {
            return "Current: \(active)"
        }
        if model.isDefaultRunning {
            return "Current: default"
        }
        return "Current: none"
    }
}
