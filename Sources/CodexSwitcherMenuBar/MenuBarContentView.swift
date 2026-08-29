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

                if model.isBusy || model.isRefreshing {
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
                    profileRow(profile)
                }
            }

            Divider()

            HStack {
                Button("Add Profile", systemImage: "plus") {
                    newProfileName = ""
                    newProfileError = nil
                    showingAddProfileSheet = true
                }
                .disabled(model.profileActionsDisabled)

                Spacer()

                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await model.refresh(clearPreviousError: true)
                    }
                }
                .labelStyle(.iconOnly)
                .help("Refresh running profiles")
                .disabled(model.isBusy || model.isRefreshing)
            }

            Toggle(
                "Allow Multiple Windows",
                isOn: Binding(
                    get: { model.allowsMultipleProfileWindows },
                    set: { model.setAllowsMultipleProfileWindows($0) }
                )
            )
            .toggleStyle(.switch)
            .help(
                "When off, opening a profile closes other named profile windows. "
                    + "The default ChatGPT window stays open."
            )
            .disabled(model.isBusy)

            Button("Open Profiles Folder") {
                NSWorkspace.shared.open(model.profilesRootURL)
            }

            Button(model.launchAtLoginEnabled ? "Disable Launch at Login" : "Enable Launch at Login") {
                model.toggleLaunchAtLogin()
            }
            .disabled(model.isBusy)

            if let lastError = model.lastError {
                Divider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)

                    Text(lastError)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)

                    Button {
                        model.dismissError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss error")
                }
            }

            Divider()

            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
        .padding(14)
        .frame(width: 340)
        .sheet(isPresented: $showingAddProfileSheet) {
            addProfileSheet
        }
    }

    private func profileRow(_ profile: CodexProfile) -> some View {
        let isRunning = model.isProfileRunning(profile.name)

        return HStack(spacing: 8) {
            Button {
                Task {
                    await model.openProfile(profile.name)
                }
            } label: {
                HStack(spacing: 8) {
                    profileStatusIndicator(for: profile.name, isRunning: isRunning)

                    Text(profile.name)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(profileActionHelp(isRunning: isRunning))
            .accessibilityLabel(isRunning ? "Focus \(profile.name)" : "Open \(profile.name)")
            .accessibilityHint(profileActionHelp(isRunning: isRunning))

            if model.allowsMultipleProfileWindows, isRunning {
                Button(role: .destructive) {
                    Task {
                        await model.quitProfile(profile.name)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Quit this profile window")
                .accessibilityLabel("Quit \(profile.name) window")
            }
        }
        .disabled(model.profileActionsDisabled)
    }

    private func profileActionHelp(isRunning: Bool) -> String {
        if model.allowsMultipleProfileWindows {
            return isRunning
                ? "Focus this profile window"
                : "Open this profile without closing other profile windows"
        }
        return isRunning
            ? "Focus this profile and close other named profile windows"
            : "Open this profile and close other named profile windows"
    }

    @ViewBuilder
    private func profileStatusIndicator(for name: String, isRunning: Bool) -> some View {
        if let operation = model.operation(for: name) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 12, height: 12)
                .help(operation.progressDescription)
                .accessibilityLabel(operation.progressDescription)
        } else {
            Image(systemName: isRunning ? "circle.fill" : "circle")
                .font(.system(size: 8))
                .foregroundStyle(isRunning ? Color.green : Color.secondary)
                .frame(width: 12, height: 12)
                .accessibilityLabel(isRunning ? "Running" : "Not running")
        }
    }

    private var summary: String {
        if model.isRefreshing, !model.runtimeStateIsReliable {
            return "Checking running profiles…"
        }
        guard model.runtimeStateIsReliable else {
            return "Running state unavailable"
        }

        let count = model.runningProfileNames.count
        if count == 0 {
            return model.isDefaultRunning ? "Running: default" : "No instances running"
        }
        if count == 1, let name = model.runningProfileNames.first {
            return model.isDefaultRunning ? "Running: \(name) + default" : "Running: \(name)"
        }
        return model.isDefaultRunning
            ? "\(count) profiles + default running"
            : "\(count) profiles running"
    }

    private var addProfileSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Profile")
                .font(.title2.weight(.semibold))

            Text(addProfileDescription)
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
                .disabled(
                    newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.profileActionsDisabled
                )
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func submitNewProfile() {
        guard !model.profileActionsDisabled,
              !newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return
        }

        if let profileName = model.createProfile(named: newProfileName) {
            showingAddProfileSheet = false
            Task {
                await model.openProfile(profileName)
            }
        } else {
            newProfileError = model.lastError ?? "The profile could not be created."
        }
    }

    private var addProfileDescription: String {
        let base = "A new profile starts empty. Authentication and chat history are not copied. "
            + "Sign in separately when the desktop app opens it for the first time."
        if model.allowsMultipleProfileWindows {
            return "\(base) Existing profile windows stay open."
        }
        return "\(base) Other named profile windows close after the new profile opens; "
            + "the default ChatGPT window stays open."
    }
}
