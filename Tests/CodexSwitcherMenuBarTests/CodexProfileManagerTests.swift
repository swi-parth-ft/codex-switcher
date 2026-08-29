import Darwin
import Foundation
import Testing
@testable import CodexSwitcherMenuBar

@Suite("Codex profile manager")
struct CodexProfileManagerTests {
    private let validProfileNames = [
        "a",
        "work",
        "work-2",
        "account_1",
        "team.alpha",
        String(repeating: "a", count: 64),
    ]

    private let invalidProfileNames = [
        "",
        ".",
        "..",
        "Work",
        " work",
        "work ",
        "-work",
        "_work",
        ".work",
        "../escape",
        "nested/profile",
        #"nested\profile"#,
        "line\nbreak",
        "équipe",
        "work🙂",
        String(repeating: "a", count: 65),
    ]

    @Test("Profile names follow the strict allowlist")
    func validatesProfileNames() {
        let manager = CodexProfileManager()

        for name in validProfileNames {
            do {
                try manager.validateProfileName(name)
            } catch {
                Issue.record("Expected profile name '\(name)' to be valid, but got: \(error)")
            }
        }

        for name in invalidProfileNames {
            var rejected = false
            do {
                try manager.validateProfileName(name)
            } catch {
                rejected = true
            }
            #expect(rejected, "Expected profile name '\(name)' to be rejected")
        }
    }

    @Test("Rejected names do not create filesystem entries")
    func invalidNamesDoNotMutateFilesystem() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        for name in invalidProfileNames {
            var rejected = false
            do {
                _ = try manager.createProfile(named: name)
            } catch {
                rejected = true
            }
            #expect(rejected, "Expected createProfile to reject '\(name)'")
            #expect(!fileManager.fileExists(atPath: profilesRoot.path))
        }

        #expect(!fileManager.fileExists(atPath: sandbox.appendingPathComponent("escape").path))
    }

    @Test("Listing profiles creates a private root directory")
    func createsProfilesRootWithPrivatePermissions() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(try manager.profiles().isEmpty)
        #expect(try permissions(of: profilesRoot, using: fileManager) == 0o700)
    }

    @Test("A regular file cannot stand in for the profiles root")
    func rejectsNonDirectoryProfilesRoot() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles")
        try Data("not a directory".utf8).write(to: profilesRoot)
        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(throws: (any Error).self) {
            _ = try manager.profiles()
        }
        #expect(throws: (any Error).self) {
            _ = try manager.createProfile(named: "work")
        }
        #expect(try Data(contentsOf: profilesRoot) == Data("not a directory".utf8))
    }

    @Test("Creating a profile creates only private empty directories")
    func createsEmptyPrivateProfileWithoutCopyingDefaultState() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let defaultHome = sandbox.appendingPathComponent("default-home", isDirectory: true)
        let defaultUserData = sandbox.appendingPathComponent("default-user-data", isDirectory: true)
        try fileManager.createDirectory(at: defaultHome, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: defaultUserData, withIntermediateDirectories: true)

        for filename in ["auth.json", ".codex-global-state.json", "session_index.jsonl", "history.jsonl"] {
            try Data("sensitive".utf8).write(to: defaultHome.appendingPathComponent(filename))
        }
        for directory in ["sessions", "archived_sessions", "worktrees"] {
            try fileManager.createDirectory(
                at: defaultHome.appendingPathComponent(directory, isDirectory: true),
                withIntermediateDirectories: false
            )
        }
        try Data("cookie-state".utf8).write(to: defaultUserData.appendingPathComponent("Cookies"))

        let manager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: profilesRoot,
            defaultHomeURL: defaultHome,
            defaultUserDataURL: defaultUserData,
            appCandidateURLs: []
        )
        let profile = try manager.createProfile(named: "work")

        #expect(try fileManager.contentsOfDirectory(atPath: profile.homeURL.path).isEmpty)
        #expect(try fileManager.contentsOfDirectory(atPath: profile.userDataURL.path).isEmpty)
        #expect(try permissions(of: profilesRoot, using: fileManager) == 0o700)
        #expect(try permissions(of: profile.rootURL, using: fileManager) == 0o700)
        #expect(try permissions(of: profile.homeURL, using: fileManager) == 0o700)
        #expect(try permissions(of: profile.userDataURL, using: fileManager) == 0o700)
    }

    @Test("A symlink cannot stand in for the profiles root")
    func rejectsSymlinkedProfilesRoot() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(at: profilesRoot, withDestinationURL: outside)

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(throws: (any Error).self) {
            _ = try manager.profiles()
        }
        #expect(throws: (any Error).self) {
            _ = try manager.createProfile(named: "work")
        }
        #expect(throws: (any Error).self) {
            _ = try manager.profiles()
        }
        #expect(try fileManager.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test("A symlink cannot stand in for a profile directory")
    func rejectsSymlinkedProfileRoot() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        try fileManager.createDirectory(at: profilesRoot, withIntermediateDirectories: false)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(
            at: profilesRoot.appendingPathComponent("work", isDirectory: true),
            withDestinationURL: outside
        )

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(throws: (any Error).self) {
            _ = try manager.createProfile(named: "work")
        }
        #expect(throws: (any Error).self) {
            _ = try manager.profiles()
        }
        #expect(try fileManager.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test("The global lifecycle lock cannot be a symbolic link")
    func rejectsSymlinkedGlobalLifecycleLock() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside-lock")
        let lockURL = profilesRoot.appendingPathComponent(".lifecycle.lock")
        try fileManager.createDirectory(at: profilesRoot, withIntermediateDirectories: false)
        try Data("outside-sentinel".utf8).write(to: outside)
        try fileManager.createSymbolicLink(at: lockURL, withDestinationURL: outside)

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )
        var rejectedPath: String?
        do {
            try manager.launchProfileAlongside(named: "work")
            Issue.record("Expected a symbolic global lifecycle lock to be rejected")
        } catch let error as CodexProfileManagerError {
            if case let .unsafeSymbolicLink(path) = error {
                rejectedPath = path
            } else {
                Issue.record("Expected unsafeSymbolicLink, but got: \(error)")
            }
        } catch {
            Issue.record("Expected CodexProfileManagerError, but got: \(error)")
        }

        #expect(rejectedPath == lockURL.path)
        #expect(try Data(contentsOf: outside) == Data("outside-sentinel".utf8))
        #expect(!fileManager.fileExists(
            atPath: profilesRoot.appendingPathComponent("work", isDirectory: true).path
        ))
    }

    @Test("A profile launch lock cannot be a symbolic link")
    func rejectsSymlinkedProfileLaunchLock() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside-lock")
        let lockURL = profilesRoot.appendingPathComponent(".work.launch.lock")
        try fileManager.createDirectory(at: profilesRoot, withIntermediateDirectories: false)
        try Data("outside-sentinel".utf8).write(to: outside)
        try fileManager.createSymbolicLink(at: lockURL, withDestinationURL: outside)

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )
        var rejectedPath: String?
        do {
            try manager.launchProfileAlongside(named: "work")
            Issue.record("Expected a symbolic profile launch lock to be rejected")
        } catch let error as CodexProfileManagerError {
            if case let .unsafeSymbolicLink(path) = error {
                rejectedPath = path
            } else {
                Issue.record("Expected unsafeSymbolicLink, but got: \(error)")
            }
        } catch {
            Issue.record("Expected CodexProfileManagerError, but got: \(error)")
        }

        #expect(rejectedPath == lockURL.path)
        #expect(try Data(contentsOf: outside) == Data("outside-sentinel".utf8))
        #expect(!fileManager.fileExists(
            atPath: profilesRoot.appendingPathComponent("work", isDirectory: true).path
        ))
    }

    @Test("An externally held lifecycle lock prevents launching a profile")
    func heldGlobalLifecycleLockFailsClosedBeforeLaunch() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let lockURL = profilesRoot.appendingPathComponent(".lifecycle.lock")
        let profileLockURL = profilesRoot.appendingPathComponent(".work.launch.lock")
        let profileRoot = profilesRoot.appendingPathComponent("work", isDirectory: true)
        try fileManager.createDirectory(at: profilesRoot, withIntermediateDirectories: false)

        let externalDescriptor = try acquireTestLock(at: lockURL)
        defer {
            _ = flock(externalDescriptor, LOCK_UN)
            _ = Darwin.close(externalDescriptor)
        }

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )
        var wasBusy = false
        do {
            try manager.launchProfileAlongside(named: "work")
            Issue.record("Expected the externally held lifecycle lock to block the launch")
        } catch CodexProfileManagerError.lifecycleOperationBusy {
            wasBusy = true
        } catch {
            Issue.record("Expected lifecycleOperationBusy, but got: \(error)")
        }

        #expect(wasBusy)
        #expect(!fileManager.fileExists(atPath: profileLockURL.path))
        #expect(!fileManager.fileExists(atPath: profileRoot.path))
    }

    @Test("Profile data directories cannot be symbolic links", arguments: ["home", "electron-user-data"])
    func rejectsSymlinkedProfileDataDirectory(component: String) throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let profileRoot = profilesRoot.appendingPathComponent("work", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        try fileManager.createDirectory(at: profileRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(
            at: profileRoot.appendingPathComponent(component, isDirectory: true),
            withDestinationURL: outside
        )

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(throws: (any Error).self) {
            _ = try manager.createProfile(named: "work")
        }
        #expect(try fileManager.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test("Profile data directories cannot be regular files", arguments: ["home", "electron-user-data"])
    func rejectsRegularFileProfileDataDirectory(component: String) throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let profilesRoot = sandbox.appendingPathComponent("profiles", isDirectory: true)
        let profileRoot = profilesRoot.appendingPathComponent("work", isDirectory: true)
        try fileManager.createDirectory(at: profileRoot, withIntermediateDirectories: true)
        try Data("not a directory".utf8).write(to: profileRoot.appendingPathComponent(component))

        let manager = makeManager(
            fileManager: fileManager,
            sandbox: sandbox,
            profilesRoot: profilesRoot
        )

        #expect(throws: (any Error).self) {
            _ = try manager.createProfile(named: "work")
        }
        #expect(throws: (any Error).self) {
            _ = try manager.profiles()
        }
    }

    @Test("Application resolution uses the first installed candidate")
    func resolvesApplicationCandidatesInOrder() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let chatGPT = sandbox.appendingPathComponent("ChatGPT.app", isDirectory: true)
        let legacyCodex = sandbox.appendingPathComponent("Codex.app", isDirectory: true)
        try makeAppBundle(at: chatGPT, identifier: "com.openai.codex", using: fileManager)
        try makeAppBundle(at: legacyCodex, identifier: "com.openai.codex", using: fileManager)

        let manager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: sandbox.appendingPathComponent("profiles"),
            defaultHomeURL: sandbox.appendingPathComponent("default-home"),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data"),
            appCandidateURLs: [chatGPT, legacyCodex]
        )

        #expect(try manager.resolveAppURL() == chatGPT.standardizedFileURL)
    }

    @Test("Application resolution skips missing candidates and fails when none exist")
    func resolvesFallbackApplicationAndReportsMissingApplication() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let missing = sandbox.appendingPathComponent("Missing.app", isDirectory: true)
        let fallback = sandbox.appendingPathComponent("Codex.app", isDirectory: true)
        try makeAppBundle(at: fallback, identifier: "com.openai.codex", using: fileManager)

        let fallbackManager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: sandbox.appendingPathComponent("profiles"),
            defaultHomeURL: sandbox.appendingPathComponent("default-home"),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data"),
            appCandidateURLs: [missing, fallback]
        )
        #expect(try fallbackManager.resolveAppURL() == fallback.standardizedFileURL)

        let missingManager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: sandbox.appendingPathComponent("profiles"),
            defaultHomeURL: sandbox.appendingPathComponent("default-home"),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data"),
            appCandidateURLs: [missing]
        )
        #expect(throws: (any Error).self) {
            _ = try missingManager.resolveAppURL()
        }
    }

    @Test("Application resolution rejects an unexpected bundle identifier")
    func rejectsUnexpectedApplicationBundle() throws {
        let fileManager = FileManager()
        let sandbox = try makeSandbox(using: fileManager)
        defer { try? fileManager.removeItem(at: sandbox) }

        let impostor = sandbox.appendingPathComponent("ChatGPT.app", isDirectory: true)
        let fallback = sandbox.appendingPathComponent("Codex.app", isDirectory: true)
        try makeAppBundle(at: impostor, identifier: "com.example.impostor", using: fileManager)
        try makeAppBundle(at: fallback, identifier: "com.openai.codex", using: fileManager)

        let fallbackManager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: sandbox.appendingPathComponent("profiles"),
            defaultHomeURL: sandbox.appendingPathComponent("default-home"),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data"),
            appCandidateURLs: [impostor, fallback]
        )
        #expect(try fallbackManager.resolveAppURL() == fallback.standardizedFileURL)

        let manager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: sandbox.appendingPathComponent("profiles"),
            defaultHomeURL: sandbox.appendingPathComponent("default-home"),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data"),
            appCandidateURLs: [impostor]
        )

        #expect(throws: (any Error).self) {
            _ = try manager.resolveAppURL()
        }
    }

    @Test("Process argument parsing preserves spaces and argument boundaries")
    func parsesExactProcessArguments() {
        let arguments = [
            "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
            "--user-data-dir=/Users/Example User/.codex-profiles/work/electron-user-data",
            "--flag",
            "value with spaces",
        ]
        let buffer = makeProcessArgumentsBuffer(
            executablePath: arguments[0],
            arguments: arguments
        )

        #expect(CodexProfileManager.parseProcessArgumentsBuffer(buffer) == arguments)
        #expect(CodexProfileManager.parseProcessArgumentsBuffer([]) == nil)
    }

    @Test("Electron user-data environment selection rejects empty and duplicate values")
    func parsesElectronUserDataEnvironmentSelection() {
        let path = "/Users/Example User/.codex-profiles/work/electron-user-data"

        #expect(CodexProfileManager.electronUserDataSelection(in: []) == .absent)
        #expect(
            CodexProfileManager.electronUserDataSelection(
                in: ["CODEX_ELECTRON_USER_DATA_PATH=\(path)"]
            ) == .path(path)
        )
        #expect(
            CodexProfileManager.electronUserDataSelection(
                in: ["CODEX_ELECTRON_USER_DATA_PATH="]
            ) == .invalid
        )
        #expect(
            CodexProfileManager.electronUserDataSelection(
                in: ["CODEX_ELECTRON_USER_DATA_PATH"]
            ) == .invalid
        )
        #expect(
            CodexProfileManager.electronUserDataSelection(
                in: [
                    "CODEX_ELECTRON_USER_DATA_PATH=\(path)",
                    "CODEX_ELECTRON_USER_DATA_PATH=\(path)",
                ]
            ) == .invalid
        )
    }

    @Test("Process configurations identify default and named profiles")
    func identifiesDefaultAndNamedProfiles() {
        let fixture = makeIdentityFixture()

        let implicitDefault = CodexProfileManager.ProcessSnapshot(
            arguments: ["/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"],
            environment: []
        )
        #expect(
            fixture.manager.profileIdentity(
                in: implicitDefault,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == .defaultProfile
        )

        let explicitDefault = CodexProfileManager.ProcessSnapshot(
            arguments: [
                "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
                "--user-data-dir=\(fixture.defaultUserDataURL.path)",
            ],
            environment: [
                "CODEX_HOME=\(fixture.defaultHomeURL.path)",
                "CODEX_ELECTRON_USER_DATA_PATH=\(fixture.defaultUserDataURL.path)",
            ]
        )
        #expect(
            fixture.manager.profileIdentity(
                in: explicitDefault,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == .defaultProfile
        )

        let named = processSnapshot(for: fixture.work, includesElectronUserDataPath: true)
        #expect(
            fixture.manager.profileIdentity(
                in: named,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == .named("work")
        )
    }

    @Test("Strict profile identification requires the Electron user-data environment")
    func strictProfileIdentificationRejectsMissingElectronUserDataPath() {
        let fixture = makeIdentityFixture()
        let legacySnapshot = processSnapshot(
            for: fixture.work,
            includesElectronUserDataPath: false
        )

        #expect(
            fixture.manager.profileIdentity(
                in: legacySnapshot,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == nil
        )
        #expect(
            fixture.manager.profileIdentity(
                in: legacySnapshot,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: false
            ) == .named("work")
        )
    }

    @Test("Profile identification rejects crossed home and user-data directories")
    func rejectsCrossedProfileDirectories() {
        let fixture = makeIdentityFixture()
        let crossed = CodexProfileManager.ProcessSnapshot(
            arguments: [
                "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
                "--user-data-dir=\(fixture.personal.userDataURL.path)",
            ],
            environment: [
                "CODEX_HOME=\(fixture.work.homeURL.path)",
                "CODEX_ELECTRON_USER_DATA_PATH=\(fixture.personal.userDataURL.path)",
            ]
        )

        #expect(
            fixture.manager.profileIdentity(
                in: crossed,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == nil
        )
    }

    @Test("Profile identification rejects duplicate arguments and environment entries")
    func rejectsDuplicateProfileConfigurationEntries() {
        let fixture = makeIdentityFixture()
        let executable = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
        let userDataArgument = "--user-data-dir=\(fixture.work.userDataURL.path)"
        let codexHome = "CODEX_HOME=\(fixture.work.homeURL.path)"
        let electronUserData = "CODEX_ELECTRON_USER_DATA_PATH=\(fixture.work.userDataURL.path)"

        let duplicateArgument = CodexProfileManager.ProcessSnapshot(
            arguments: [executable, userDataArgument, userDataArgument],
            environment: [codexHome, electronUserData]
        )
        let duplicateHome = CodexProfileManager.ProcessSnapshot(
            arguments: [executable, userDataArgument],
            environment: [codexHome, codexHome, electronUserData]
        )
        let duplicateElectronUserData = CodexProfileManager.ProcessSnapshot(
            arguments: [executable, userDataArgument],
            environment: [codexHome, electronUserData, electronUserData]
        )

        for snapshot in [duplicateArgument, duplicateHome, duplicateElectronUserData] {
            #expect(
                fixture.manager.profileIdentity(
                    in: snapshot,
                    profiles: fixture.profiles,
                    requiresElectronUserDataPath: true
                ) == nil
            )
        }
    }

    @Test("Profile identification preserves paths containing spaces")
    func identifiesProfilePathsContainingSpaces() {
        let fixture = makeIdentityFixture(pathPrefix: "/Users/Example User/Codex Profiles")
        let snapshot = CodexProfileManager.ProcessSnapshot(
            arguments: [
                "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
                "--user-data-dir",
                fixture.work.userDataURL.path,
            ],
            environment: [
                "CODEX_HOME=\(fixture.work.homeURL.path)",
                "CODEX_ELECTRON_USER_DATA_PATH=\(fixture.work.userDataURL.path)",
            ]
        )

        #expect(
            fixture.manager.profileIdentity(
                in: snapshot,
                profiles: fixture.profiles,
                requiresElectronUserDataPath: true
            ) == .named("work")
        )
    }

    private func makeManager(
        fileManager: FileManager,
        sandbox: URL,
        profilesRoot: URL
    ) -> CodexProfileManager {
        CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: profilesRoot,
            defaultHomeURL: sandbox.appendingPathComponent("default-home", isDirectory: true),
            defaultUserDataURL: sandbox.appendingPathComponent("default-user-data", isDirectory: true),
            appCandidateURLs: []
        )
    }

    private func makeIdentityFixture(
        pathPrefix: String = "/Users/tester/Codex Profiles"
    ) -> (
        manager: CodexProfileManager,
        work: CodexProfile,
        personal: CodexProfile,
        profiles: [CodexProfile],
        defaultHomeURL: URL,
        defaultUserDataURL: URL
    ) {
        let fileManager = FileManager()
        let root = URL(fileURLWithPath: pathPrefix, isDirectory: true)
        let profilesRoot = root.appendingPathComponent("profiles", isDirectory: true)
        let defaultHomeURL = root.appendingPathComponent("default-home", isDirectory: true)
        let defaultUserDataURL = root.appendingPathComponent("default-user-data", isDirectory: true)
        let work = CodexProfile(
            name: "work",
            rootURL: profilesRoot.appendingPathComponent("work", isDirectory: true)
        )
        let personal = CodexProfile(
            name: "personal",
            rootURL: profilesRoot.appendingPathComponent("personal", isDirectory: true)
        )
        let manager = CodexProfileManager(
            fileManager: fileManager,
            profilesRootURL: profilesRoot,
            defaultHomeURL: defaultHomeURL,
            defaultUserDataURL: defaultUserDataURL,
            appCandidateURLs: []
        )
        return (
            manager,
            work,
            personal,
            [work, personal],
            defaultHomeURL,
            defaultUserDataURL
        )
    }

    private func processSnapshot(
        for profile: CodexProfile,
        includesElectronUserDataPath: Bool
    ) -> CodexProfileManager.ProcessSnapshot {
        var environment = ["CODEX_HOME=\(profile.homeURL.path)"]
        if includesElectronUserDataPath {
            environment.append("CODEX_ELECTRON_USER_DATA_PATH=\(profile.userDataURL.path)")
        }
        return CodexProfileManager.ProcessSnapshot(
            arguments: [
                "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
                "--user-data-dir=\(profile.userDataURL.path)",
            ],
            environment: environment
        )
    }

    private func makeSandbox(using fileManager: FileManager) throws -> URL {
        let sandbox = fileManager.temporaryDirectory
            .appendingPathComponent("CodexSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: sandbox, withIntermediateDirectories: false)
        return sandbox
    }

    private func acquireTestLock(at url: URL) throws -> Int32 {
        let descriptor = url.path.withCString { path in
            Darwin.open(
                path,
                O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
                mode_t(0o600)
            )
        }
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let lockError = errno
            _ = Darwin.close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(lockError))
        }
        return descriptor
    }

    private func makeAppBundle(
        at appURL: URL,
        identifier: String,
        using fileManager: FileManager
    ) throws {
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let executableURL = macOSURL.appendingPathComponent("TestApp")
        try fileManager.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleExecutable": "TestApp",
            "CFBundleIdentifier": identifier,
            "CFBundleName": appURL.deletingPathExtension().lastPathComponent,
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        try Data().write(to: executableURL)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
    }

    private func makeProcessArgumentsBuffer(
        executablePath: String,
        arguments: [String]
    ) -> [UInt8] {
        var count = Int32(arguments.count)
        var buffer = withUnsafeBytes(of: &count) { Array($0) }
        buffer.append(contentsOf: executablePath.utf8)
        buffer.append(0)
        buffer.append(0)
        for argument in arguments {
            buffer.append(contentsOf: argument.utf8)
            buffer.append(0)
        }
        return buffer
    }

    private func permissions(of url: URL, using fileManager: FileManager) throws -> Int {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        let value = try #require(attributes[.posixPermissions] as? NSNumber)
        return value.intValue & 0o777
    }
}
