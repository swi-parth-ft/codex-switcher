import SwiftUI

struct ContentView: View {
    @ObservedObject var model: CodexSwitcherViewModel
    @State private var showingAddProfileSheet = false
    @State private var newProfileName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Codex Switcher")
                    .font(.system(size: 24, weight: .semibold))
                Text(statusLine)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                if let lastError = model.lastError {
                    Text(lastError)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Profiles")
                    .font(.headline)
                if model.profiles.isEmpty {
                    Text("No profiles found in ~/.codex-profiles")
                        .font(.system(size: 13))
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
                                    Text("Active")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isSwitching)
                    }
                }
            }

            HStack(spacing: 12) {
                Button("Add Profile") {
                    newProfileName = ""
                    showingAddProfileSheet = true
                }
                .disabled(model.isSwitching)

                Button("Refresh") {
                    Task {
                        await model.refresh()
                    }
                }
                .disabled(model.isSwitching)

                Button("Relaunch Current") {
                    model.relaunchCurrent()
                }
                .disabled(model.activeProfileName == nil || model.isSwitching)

                Button("Open Profiles Folder") {
                    NSWorkspace.shared.open(model.profileManager.profilesRootURL)
                }
            }

            Toggle("Launch at login", isOn: Binding(
                get: { model.launchAtLoginEnabled },
                set: { _ in model.toggleLaunchAtLogin() }
            ))
            .toggleStyle(.switch)

            if model.isSwitching {
                ProgressView("Switching profile...")
                    .padding(.top, 8)
            }

            Spacer()
        }
        .padding(20)
        .sheet(isPresented: $showingAddProfileSheet) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Add Profile")
                    .font(.system(size: 20, weight: .semibold))

                Text("Enter a profile name. The app will create it and open Codex in that profile.")
                    .foregroundStyle(.secondary)

                TextField("Profile name", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitNewProfile()
                    }

                HStack {
                    Spacer()

                    Button("Cancel") {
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
    }

    private var statusLine: String {
        if let active = model.activeProfileName {
            return "Current profile: \(active)"
        }
        if model.isDefaultRunning {
            return "Current profile: default"
        }
        return "Current profile: none"
    }

    private func submitNewProfile() {
        let trimmed = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showingAddProfileSheet = false
        model.createProfile(named: trimmed)
    }
}
