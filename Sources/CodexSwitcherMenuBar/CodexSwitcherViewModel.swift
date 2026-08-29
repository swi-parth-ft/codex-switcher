import Foundation

@MainActor
final class CodexSwitcherViewModel: ObservableObject {
    @Published var profiles: [CodexProfile] = []
    @Published var activeProfileName: String?
    @Published var isDefaultRunning = false
    @Published var isSwitching = false
    @Published var lastError: String?
    @Published var launchAtLoginEnabled = false

    let profileManager = CodexProfileManager()
    let launchAtLoginManager = LaunchAtLoginManager()

    init() {
        reloadProfileList()
        Task {
            await refresh()
        }
    }

    func refresh() async {
        reloadProfileList()

        let snapshot = await Task.detached { [profileManager] in
            (
                profileManager.currentRunningProfileName(),
                profileManager.defaultCodexIsRunning()
            )
        }.value

        activeProfileName = snapshot.0
        isDefaultRunning = snapshot.1
    }

    private func reloadProfileList() {
        do {
            profiles = try profileManager.profiles()
        } catch {
            profiles = []
            lastError = error.localizedDescription
        }
        launchAtLoginEnabled = launchAtLoginManager.isInstalled
    }

    func switchToProfile(_ name: String) {
        guard !isSwitching else { return }
        isSwitching = true
        lastError = nil

        Task.detached { [profileManager] in
            let errorMessage: String?
            do {
                try profileManager.switchToProfile(named: name)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }

            await MainActor.run {
                self.lastError = errorMessage
                self.isSwitching = false
                Task {
                    await self.refresh()
                }
            }
        }
    }

    @discardableResult
    func createProfile(named rawName: String) -> Bool {
        let name = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        do {
            try profileManager.validateProfileName(name)
            try profileManager.createProfile(named: name)
        } catch {
            lastError = error.localizedDescription
            return false
        }

        switchToProfile(name)
        return true
    }

    func relaunchCurrent() {
        guard let activeProfileName else { return }
        switchToProfile(activeProfileName)
    }

    func toggleLaunchAtLogin() {
        do {
            if launchAtLoginManager.isInstalled {
                try launchAtLoginManager.uninstall()
            } else {
                try launchAtLoginManager.install()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        Task {
            await refresh()
        }
    }

}
