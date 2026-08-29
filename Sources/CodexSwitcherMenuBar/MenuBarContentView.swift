import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @ObservedObject var model: CodexSwitcherViewModel
    @State private var showingAddProfileSheet = false
    @State private var newProfileName = ""
    @State private var newProfileError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex Switcher")
                        .font(.headline)

                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if model.isSwitching {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if model.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No profiles yet")
                        .font(.subheadline.weight(.medium))
                    Text("Create one to open the desktop app with separate Codex data.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(model.profiles, id: \.name) { profile in
                    Button {
                        model.switchToProfile(profile.name)
                    } label: {
                        HStack {
                            Text(profile.name)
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

            HStack {
                Button("Add Profile", systemImage: "plus") {
                    newProfileName = ""
                    newProfileError = nil
                    showingAddProfileSheet = true
                }
                .disabled(model.isSwitching)

                Spacer()

                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await model.refresh()
                    }
                }
                .labelStyle(.iconOnly)
                .help("Refresh")
                .disabled(model.isSwitching)
            }

            Button("Relaunch Current") {
                model.relaunchCurrent()
            }
            .disabled(model.activeProfileName == nil || model.isSwitching)

            Button("Open Profiles Folder") {
                NSWorkspace.shared.open(model.profileManager.profilesRootURL)
            }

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
        .padding(14)
        .frame(width: 320)
        .sheet(isPresented: $showingAddProfileSheet) {
            addProfileSheet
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

    private var addProfileSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Profile")
                .font(.title2.weight(.semibold))

            Text("A new profile starts empty. Authentication and chat history are not copied. Sign in separately when the desktop app opens it for the first time.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Profile name", text: $newProfileName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submitNewProfile)

            if let newProfileError {
                Text(newProfileError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Use 1–64 letters, numbers, dots, underscores, or hyphens, beginning with a letter or number. Names are saved in lowercase; '.' and '..' are not allowed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()

                Button("Cancel", role: .cancel) {
                    showingAddProfileSheet = false
                }

                Button("Create and Open") {
                    submitNewProfile()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func submitNewProfile() {
        if model.createProfile(named: newProfileName) {
            showingAddProfileSheet = false
        } else {
            newProfileError = model.lastError
        }
    }
}
