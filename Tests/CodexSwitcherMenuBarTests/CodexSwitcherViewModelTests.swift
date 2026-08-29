import Foundation
import Testing
@testable import CodexSwitcherMenuBar

@Suite("Codex switcher view model")
@MainActor
struct CodexSwitcherViewModelTests {
    @Test("Multiple profile windows are disabled by default")
    func defaultsToSingleWindowMode() {
        let manager = FakeCodexProfileManager(profileNames: ["a"], running: [])
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )

        #expect(!model.allowsMultipleProfileWindows)
    }

    @Test("The multiple-window preference survives model reconstruction")
    func persistsMultipleWindowPreference() {
        let defaults = isolatedUserDefaults()
        let manager = FakeCodexProfileManager(profileNames: ["a"], running: [])
        let firstModel = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: defaults
        )

        firstModel.setAllowsMultipleProfileWindows(true)

        let restoredModel = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: defaults.reconstructedDefaults()
        )
        #expect(restoredModel.allowsMultipleProfileWindows)

        restoredModel.setAllowsMultipleProfileWindows(false)
        let restoredAgain = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: defaults.reconstructedDefaults()
        )
        #expect(!restoredAgain.allowsMultipleProfileWindows)
    }

    @Test("Refresh publishes named and default profiles together")
    func refreshesAllRunningProfiles() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .named("b"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )

        await model.refresh()

        #expect(model.runningProfileNames == Set(["a", "b"]))
        #expect(model.isDefaultRunning)
        #expect(model.runtimeStateIsReliable)
        #expect(!model.isRefreshing)
    }

    @Test("Single-window mode routes a click through exclusive switching")
    func opensExclusivelyByDefault() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()

        await model.openProfile("b")

        #expect(manager.calls.contains(.switchExclusively("b")))
        #expect(!manager.calls.contains(.launchAlongside("b")))
        #expect(model.runningProfileNames == Set(["b"]))
        #expect(model.isDefaultRunning)
        #expect(!model.isBusy)
    }

    @Test("Multiple-window mode opens B alongside A")
    func launchesAlongsideWhenMultipleWindowsAreAllowed() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)

        await model.openProfile("b")

        #expect(manager.calls.contains(.launchAlongside("b")))
        #expect(!manager.calls.contains(.switchExclusively("b")))
        #expect(model.runningProfileNames == Set(["a", "b"]))
        #expect(model.isDefaultRunning)
        #expect(!model.isBusy)
    }

    @Test("Disabling multiple windows waits until the next profile click to converge")
    func disablingMultipleWindowsDoesNotImmediatelyQuitProfiles() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .named("b"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)
        let callsBeforeDisabling = manager.calls

        model.setAllowsMultipleProfileWindows(false)

        #expect(manager.calls == callsBeforeDisabling)
        #expect(model.runningProfileNames == Set(["a", "b"]))
        #expect(model.isDefaultRunning)

        await model.openProfile("a")

        #expect(manager.calls.contains(.switchExclusively("a")))
        #expect(model.runningProfileNames == Set(["a"]))
        #expect(model.isDefaultRunning)
    }

    @Test("Repeated open requests in multiple-window mode do not duplicate an instance")
    func repeatedOpenDoesNotLaunchADuplicateInstance() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a"],
            running: [.named("a"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)

        await model.openProfile("a")
        await model.openProfile("a")

        #expect(manager.calls.filter { $0 == .launchAlongside("a") }.count == 2)
        #expect(!manager.calls.contains(.focus("a")))
        #expect(manager.runningInstanceCount(named: "a") == 1)
        #expect(model.runningProfileNames == Set(["a"]))
        #expect(model.isDefaultRunning)
    }

    @Test("Quitting B preserves A and the default ChatGPT window")
    func quitsOnlyTheRequestedProfile() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .named("b"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)

        await model.quitProfile("b")

        #expect(manager.calls.contains(.quit("b")))
        #expect(model.runningProfileNames == Set(["a"]))
        #expect(model.isDefaultRunning)
        #expect(!model.isBusy)
    }

    @Test("A newly created profile opens using the current window mode")
    func createdProfilesUseCurrentWindowMode() async throws {
        let manager = FakeCodexProfileManager(
            profileNames: ["a"],
            running: [.named("a"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()

        let singleWindowProfile = try #require(model.createProfile(named: " B "))
        await model.openProfile(singleWindowProfile)

        #expect(singleWindowProfile == "b")
        #expect(manager.calls.contains(.switchExclusively("b")))
        #expect(model.runningProfileNames == Set(["b"]))
        #expect(model.isDefaultRunning)

        model.setAllowsMultipleProfileWindows(true)
        let multipleWindowProfile = try #require(model.createProfile(named: " C "))
        await model.openProfile(multipleWindowProfile)

        #expect(multipleWindowProfile == "c")
        #expect(manager.calls.contains(.launchAlongside("c")))
        #expect(!manager.calls.contains(.switchExclusively("c")))
        #expect(model.runningProfileNames == Set(["b", "c"]))
        #expect(model.isDefaultRunning)
    }

    @Test("A second process action is ignored while the first is busy")
    func serializesProcessActions() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a")]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)
        manager.blockNextLaunch()

        let firstAction = Task { @MainActor in
            await model.openProfile("b")
        }
        defer { manager.releaseBlockedLaunch() }

        let didStart = await eventually { manager.blockedLaunchStarted }
        #expect(didStart)
        #expect(model.isBusy)

        model.setAllowsMultipleProfileWindows(false)
        await model.quitProfile("a")

        #expect(model.allowsMultipleProfileWindows)
        #expect(!manager.calls.contains(.quit("a")))
        manager.releaseBlockedLaunch()
        await firstAction.value
        #expect(!model.isBusy)
    }

    @Test("A failed action still refreshes and releases the busy state")
    func refreshesAfterActionFailure() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a")]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        model.setAllowsMultipleProfileWindows(true)
        let refreshCountBeforeAction = manager.runningProfilesCallCount
        manager.failLaunches(with: "synthetic launch failure")

        await model.openProfile("b")

        #expect(manager.runningProfilesCallCount == refreshCountBeforeAction + 1)
        #expect(model.runningProfileNames == Set(["a"]))
        #expect(!model.isBusy)
        #expect(model.runtimeStateIsReliable)
        #expect(model.lastError?.contains("Could not open 'b'") == true)
        #expect(model.lastError?.contains("synthetic launch failure") == true)
    }

    @Test("A failed refresh preserves the last trustworthy snapshot")
    func preservesLastKnownGoodSnapshot() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a"), .named("b"), .defaultProfile]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        manager.failRuntimeRefreshes(with: "synthetic refresh failure")

        await model.refresh(clearPreviousError: true)

        #expect(model.runningProfileNames == Set(["a", "b"]))
        #expect(model.isDefaultRunning)
        #expect(!model.runtimeStateIsReliable)
        #expect(!model.isRefreshing)
        #expect(model.lastError?.contains("synthetic refresh failure") == true)
    }

    @Test("A late runtime notification refreshes the process snapshot")
    func refreshesAfterLateRuntimeChange() async {
        let manager = FakeCodexProfileManager(
            profileNames: ["a", "b"],
            running: [.named("a")]
        )
        let model = CodexSwitcherViewModel(
            profileManager: manager,
            userDefaults: isolatedUserDefaults()
        )
        await model.refresh()
        manager.replaceRunning(with: [.named("a"), .named("b")])

        NotificationCenter.default.post(
            name: CodexProfileManager.runtimeDidChangeNotification,
            object: manager
        )

        let refreshed = await eventually {
            MainActor.assumeIsolated {
                model.runningProfileNames == Set(["a", "b"])
            }
        }
        #expect(refreshed)
    }

    private func eventually(
        _ condition: @escaping @Sendable () -> Bool
    ) async -> Bool {
        for _ in 0..<200 {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private func isolatedUserDefaults() -> IsolatedUserDefaults {
        IsolatedUserDefaults()
    }
}

private final class IsolatedUserDefaults: UserDefaults, @unchecked Sendable {
    private let isolatedSuiteName: String

    init() {
        let suiteName = "CodexSwitcherViewModelTests.\(UUID().uuidString)"
        isolatedSuiteName = suiteName
        super.init(suiteName: suiteName)!
        removePersistentDomain(forName: suiteName)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        removePersistentDomain(forName: isolatedSuiteName)
        synchronize()
        let preferencesURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
            .appendingPathComponent("\(isolatedSuiteName).plist")
        try? FileManager.default.removeItem(at: preferencesURL)
    }

    func reconstructedDefaults() -> UserDefaults {
        UserDefaults(suiteName: isolatedSuiteName)!
    }
}

private final class FakeCodexProfileManager: CodexProfileManaging, @unchecked Sendable {
    enum Call: Equatable {
        case profiles
        case runningProfiles
        case launchAlongside(String)
        case focus(String)
        case quit(String)
        case switchExclusively(String)
    }

    private struct State {
        var profiles: [CodexProfile]
        var running: [RunningCodexProfile]
        var calls: [Call] = []
        var nextPID: pid_t = 1_000
        var runtimeRefreshFailure: String?
        var launchFailure: String?
        var shouldBlockNextLaunch = false
        var blockedLaunchStarted = false
        var blockedLaunchReleased = false
    }

    let profilesRootURL: URL

    private let lock = NSLock()
    private let blockedLaunchGate = DispatchSemaphore(value: 0)
    private var state: State

    init(profileNames: [String], running identities: [CodexProfileIdentity]) {
        let rootURL = URL(
            fileURLWithPath: "/private/tmp/CodexSwitcherViewModelTests-\(UUID().uuidString)",
            isDirectory: true
        )
        profilesRootURL = rootURL
        let profiles = profileNames.map { name in
            CodexProfile(
                name: name,
                rootURL: rootURL.appendingPathComponent(name, isDirectory: true)
            )
        }
        let running = identities.enumerated().map { index, identity in
            RunningCodexProfile(
                identity: identity,
                processIdentity: CodexProcessIdentity(
                    processIdentifier: pid_t(100 + index),
                    startTimeSeconds: UInt64(1_000 + index),
                    startTimeMicroseconds: 0
                ),
                applicationURL: URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true)
            )
        }
        state = State(profiles: profiles, running: running)
    }

    var calls: [Call] {
        withState { $0.calls }
    }

    var runningProfilesCallCount: Int {
        withState { state in
            state.calls.count { $0 == .runningProfiles }
        }
    }

    var blockedLaunchStarted: Bool {
        withState { $0.blockedLaunchStarted }
    }

    func runningInstanceCount(named name: String) -> Int {
        withState { state in
            state.running.count { $0.identity == .named(name) }
        }
    }

    func blockNextLaunch() {
        withState { state in
            state.shouldBlockNextLaunch = true
            state.blockedLaunchStarted = false
            state.blockedLaunchReleased = false
        }
    }

    func releaseBlockedLaunch() {
        let shouldSignal = withState { state in
            guard !state.blockedLaunchReleased else { return false }
            state.blockedLaunchReleased = true
            return true
        }
        if shouldSignal {
            blockedLaunchGate.signal()
        }
    }

    func failLaunches(with message: String) {
        withState { $0.launchFailure = message }
    }

    func failRuntimeRefreshes(with message: String) {
        withState { $0.runtimeRefreshFailure = message }
    }

    func replaceRunning(with identities: [CodexProfileIdentity]) {
        withState { state in
            state.running = identities.map { identity in
                state.nextPID += 1
                return RunningCodexProfile(
                    identity: identity,
                    processIdentity: CodexProcessIdentity(
                        processIdentifier: state.nextPID,
                        startTimeSeconds: UInt64(state.nextPID),
                        startTimeMicroseconds: 0
                    ),
                    applicationURL: URL(
                        fileURLWithPath: "/Applications/ChatGPT.app",
                        isDirectory: true
                    )
                )
            }
        }
    }

    func profiles() throws -> [CodexProfile] {
        withState { state in
            state.calls.append(.profiles)
            return state.profiles
        }
    }

    func validateProfileName(_ name: String) throws {
        guard !name.isEmpty else {
            throw FakeManagerFailure(message: "empty profile name")
        }
    }

    func createProfile(named name: String) throws -> CodexProfile {
        try validateProfileName(name)
        return withState { state in
            if let existing = state.profiles.first(where: { $0.name == name }) {
                return existing
            }
            let profile = CodexProfile(
                name: name,
                rootURL: profilesRootURL.appendingPathComponent(name, isDirectory: true)
            )
            state.profiles.append(profile)
            return profile
        }
    }

    func runningProfiles() throws -> [RunningCodexProfile] {
        try withState { state in
            state.calls.append(.runningProfiles)
            if let message = state.runtimeRefreshFailure {
                throw FakeManagerFailure(message: message)
            }
            return state.running
        }
    }

    func launchProfileAlongside(named name: String) throws {
        let launchSetup = withState { state -> (shouldBlock: Bool, failure: String?) in
            state.calls.append(.launchAlongside(name))
            let shouldBlock = state.shouldBlockNextLaunch
            if shouldBlock {
                state.shouldBlockNextLaunch = false
                state.blockedLaunchStarted = true
            }
            return (shouldBlock, state.launchFailure)
        }

        if launchSetup.shouldBlock {
            blockedLaunchGate.wait()
        }
        if let failure = launchSetup.failure {
            throw FakeManagerFailure(message: failure)
        }

        withState { state in
            guard !state.running.contains(where: { $0.identity == .named(name) }) else { return }
            state.nextPID += 1
            state.running.append(
                RunningCodexProfile(
                    identity: .named(name),
                    processIdentity: CodexProcessIdentity(
                        processIdentifier: state.nextPID,
                        startTimeSeconds: UInt64(state.nextPID),
                        startTimeMicroseconds: 0
                    ),
                    applicationURL: URL(
                        fileURLWithPath: "/Applications/ChatGPT.app",
                        isDirectory: true
                    )
                )
            )
        }
    }

    func focusProfile(named name: String) throws {
        withState { $0.calls.append(.focus(name)) }
    }

    func quitProfile(named name: String) throws {
        withState { state in
            state.calls.append(.quit(name))
            state.running.removeAll { $0.identity == .named(name) }
        }
    }

    func switchExclusively(to name: String) throws {
        withState { state in
            state.calls.append(.switchExclusively(name))
            let defaultProfiles = state.running.filter { $0.identity == .defaultProfile }
            if let target = state.running.first(where: { $0.identity == .named(name) }) {
                state.running = defaultProfiles + [target]
            } else {
                state.nextPID += 1
                state.running = defaultProfiles + [
                    RunningCodexProfile(
                        identity: .named(name),
                        processIdentity: CodexProcessIdentity(
                            processIdentifier: state.nextPID,
                            startTimeSeconds: UInt64(state.nextPID),
                            startTimeMicroseconds: 0
                        ),
                        applicationURL: URL(
                            fileURLWithPath: "/Applications/ChatGPT.app",
                            isDirectory: true
                        )
                    ),
                ]
            }
        }
    }

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}

private struct FakeManagerFailure: LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { message }
}
