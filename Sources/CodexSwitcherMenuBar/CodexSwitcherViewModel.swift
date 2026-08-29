import Foundation

protocol CodexProfileManaging: Sendable {
    var profilesRootURL: URL { get }

    func profiles() throws -> [CodexProfile]
    func validateProfileName(_ name: String) throws
    @discardableResult
    func createProfile(named name: String) throws -> CodexProfile
    func runningProfiles() throws -> [RunningCodexProfile]
    func launchProfileAlongside(named name: String) throws
    func focusProfile(named name: String) throws
    func quitProfile(named name: String) throws
    func switchExclusively(to name: String) throws
}

extension CodexProfileManager: CodexProfileManaging {}

enum ProfileOperation: Equatable, Sendable {
    case switchExclusively(String)
    case launchAlongside(String)
    case quit(String)

    var profileName: String {
        switch self {
        case let .switchExclusively(name),
             let .launchAlongside(name),
             let .quit(name):
            return name
        }
    }

    var progressDescription: String {
        switch self {
        case .switchExclusively:
            return "Switching profiles"
        case .launchAlongside:
            return "Opening profile"
        case .quit:
            return "Quitting profile"
        }
    }

    var failureDescription: String {
        switch self {
        case let .switchExclusively(name):
            return "Could not switch to '\(name)'"
        case let .launchAlongside(name):
            return "Could not open '\(name)' alongside other profiles"
        case let .quit(name):
            return "Could not quit '\(name)'"
        }
    }
}

private struct RuntimeRefreshResult: Sendable {
    let runningProfileNames: Set<String>?
    let isDefaultRunning: Bool?
    let errorMessage: String?
}

@MainActor
final class CodexSwitcherViewModel: NSObject, ObservableObject {
    static let allowsMultipleProfileWindowsPreferenceKey =
        "com.codex.switcher.menubar.allowsMultipleProfileWindows"

    @Published private(set) var profiles: [CodexProfile] = []
    @Published private(set) var runningProfileNames: Set<String> = []
    @Published private(set) var isDefaultRunning = false
    @Published private(set) var allowsMultipleProfileWindows: Bool
    @Published private(set) var operation: ProfileOperation?
    @Published private(set) var isRefreshing = true
    @Published private(set) var runtimeStateIsReliable = false
    @Published private(set) var lastError: String?
    @Published private(set) var launchAtLoginEnabled = false

    let profilesRootURL: URL

    private let profileManager: any CodexProfileManaging
    private let launchAtLoginManager: LaunchAtLoginManager
    private let userDefaults: UserDefaults
    private var refreshRevision = 0

    init(
        profileManager: any CodexProfileManaging = CodexProfileManager(),
        launchAtLoginManager: LaunchAtLoginManager = LaunchAtLoginManager(),
        userDefaults: UserDefaults = .standard
    ) {
        self.profileManager = profileManager
        self.launchAtLoginManager = launchAtLoginManager
        self.userDefaults = userDefaults
        allowsMultipleProfileWindows = userDefaults.bool(
            forKey: Self.allowsMultipleProfileWindowsPreferenceKey
        )
        profilesRootURL = profileManager.profilesRootURL
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(runtimeDidChange(_:)),
            name: CodexProfileManager.runtimeDidChangeNotification,
            object: profileManager as AnyObject
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var isBusy: Bool {
        operation != nil
    }

    var profileActionsDisabled: Bool {
        isBusy || isRefreshing || !runtimeStateIsReliable
    }

    func isProfileRunning(_ name: String) -> Bool {
        runningProfileNames.contains(name)
    }

    func operation(for name: String) -> ProfileOperation? {
        guard operation?.profileName == name else { return nil }
        return operation
    }

    func refresh(clearPreviousError: Bool = false) async {
        refreshRevision += 1
        let revision = refreshRevision
        isRefreshing = true
        if clearPreviousError {
            lastError = nil
        }

        var profileErrorMessage: String?
        do {
            profiles = try profileManager.profiles()
        } catch {
            // Keep the last trustworthy list instead of making profiles disappear
            // because of a temporary filesystem error.
            profileErrorMessage = error.localizedDescription
        }
        launchAtLoginEnabled = launchAtLoginManager.isInstalled

        let runtimeResult = await Task.detached { [profileManager] in
            do {
                let running = try profileManager.runningProfiles()
                return RuntimeRefreshResult(
                    runningProfileNames: Set(running.compactMap(\.profileName)),
                    isDefaultRunning: running.contains { $0.identity == .defaultProfile },
                    errorMessage: nil
                )
            } catch {
                return RuntimeRefreshResult(
                    runningProfileNames: nil,
                    isDefaultRunning: nil,
                    errorMessage: error.localizedDescription
                )
            }
        }.value

        // A newer refresh owns the published state if requests overlap.
        guard revision == refreshRevision else { return }

        if let runningProfileNames = runtimeResult.runningProfileNames,
           let isDefaultRunning = runtimeResult.isDefaultRunning
        {
            self.runningProfileNames = runningProfileNames
            self.isDefaultRunning = isDefaultRunning
            runtimeStateIsReliable = true
        } else {
            runtimeStateIsReliable = false
        }

        if let errorMessage = profileErrorMessage ?? runtimeResult.errorMessage {
            lastError = errorMessage
        }
        isRefreshing = false
    }

    func setAllowsMultipleProfileWindows(_ isEnabled: Bool) {
        guard !isBusy else { return }
        allowsMultipleProfileWindows = isEnabled
        userDefaults.set(
            isEnabled,
            forKey: Self.allowsMultipleProfileWindowsPreferenceKey
        )
    }

    func openProfile(_ name: String) async {
        let requestedOperation: ProfileOperation = allowsMultipleProfileWindows
            ? .launchAlongside(name)
            : .switchExclusively(name)
        await perform(requestedOperation)
    }

    func quitProfile(_ name: String) async {
        await perform(.quit(name))
    }

    @discardableResult
    func createProfile(named rawName: String) -> String? {
        guard !isBusy else { return nil }

        let name = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        do {
            try profileManager.validateProfileName(name)
            try profileManager.createProfile(named: name)
            profiles = try profileManager.profiles()
            lastError = nil
            return name
        } catch {
            lastError = "Could not create '\(name)': \(error.localizedDescription)"
            return nil
        }
    }

    func dismissError() {
        lastError = nil
    }

    @objc nonisolated private func runtimeDidChange(_ notification: Notification) {
        _ = notification.name
        Task { @MainActor [weak self] in
            guard let self else { return }
            await refresh()
        }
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
        launchAtLoginEnabled = launchAtLoginManager.isInstalled
    }

    private func perform(_ requestedOperation: ProfileOperation) async {
        guard operation == nil, runtimeStateIsReliable, !isRefreshing else { return }

        operation = requestedOperation
        lastError = nil

        let operationError = await Task.detached { [profileManager] in
            do {
                switch requestedOperation {
                case let .switchExclusively(name):
                    try profileManager.switchExclusively(to: name)
                case let .launchAlongside(name):
                    try profileManager.launchProfileAlongside(named: name)
                case let .quit(name):
                    try profileManager.quitProfile(named: name)
                }
                return nil as String?
            } catch {
                return error.localizedDescription
            }
        }.value

        // Keep the UI locked until the process table has been read again.
        await refresh()
        if let operationError {
            lastError = "\(requestedOperation.failureDescription): \(operationError)"
        }
        operation = nil
    }
}
