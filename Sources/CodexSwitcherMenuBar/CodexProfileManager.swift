import AppKit
import Darwin
import Foundation

struct CodexProfile: Hashable, Sendable {
    let name: String
    let rootURL: URL

    var homeURL: URL { rootURL.appendingPathComponent("home", isDirectory: true) }
    var userDataURL: URL { rootURL.appendingPathComponent("electron-user-data", isDirectory: true) }
}

enum CodexProfileIdentity: Hashable, Sendable {
    case defaultProfile
    case named(String)

    var profileName: String? {
        guard case let .named(name) = self else { return nil }
        return name
    }

    var displayName: String {
        profileName ?? "default"
    }
}

struct CodexProcessIdentity: Hashable, Sendable {
    let processIdentifier: pid_t
    let startTimeSeconds: UInt64
    let startTimeMicroseconds: UInt64
}

struct RunningCodexProfile: Identifiable, Hashable, Sendable {
    let identity: CodexProfileIdentity
    let processIdentity: CodexProcessIdentity
    let applicationURL: URL

    var id: CodexProcessIdentity { processIdentity }
    var processIdentifier: pid_t { processIdentity.processIdentifier }
    var profileName: String? { identity.profileName }
    var displayName: String { identity.displayName }
}

enum CodexProfileManagerError: LocalizedError {
    case codexAppMissing
    case invalidApplicationBundle(String)
    case invalidProfileName(String)
    case invalidProfilesDirectory
    case unsafeSymbolicLink(String)
    case expectedDirectory(String)
    case unsafeLockFile(String)
    case lifecycleOperationBusy
    case applicationQuitRejected(String)
    case applicationQuitTimedOut(String)
    case unrecognizedRunningConfiguration
    case duplicateRunningProfile(String)
    case profileNotRunning(String)
    case profileLaunchPending(String)
    case applicationActivationFailed(String)
    case processIdentityChanged(String)
    case applicationLaunchTimedOut(String)
    case applicationCleanupSkipped(String)

    var errorDescription: String? {
        switch self {
        case .codexAppMissing:
            return "ChatGPT.app or Codex.app was not found in /Applications."
        case let .invalidApplicationBundle(path):
            return "Refusing to use an unrecognized application bundle at \(path)."
        case let .invalidProfileName(name):
            return "Invalid profile name '\(name)'. Use 1-64 lowercase letters, numbers, dots, underscores, or hyphens; the first character must be a letter or number."
        case .invalidProfilesDirectory:
            return "The profiles directory is invalid."
        case let .unsafeSymbolicLink(path):
            return "Refusing to use a symbolic link for profile storage: \(path)"
        case let .expectedDirectory(path):
            return "Expected a directory at \(path)."
        case let .unsafeLockFile(path):
            return "Refusing to use an unsafe lifecycle lock file at \(path)."
        case .lifecycleOperationBusy:
            return "Another Codex Switcher process is changing profile state. Try again after it finishes."
        case let .applicationQuitRejected(name):
            return "\(name) refused the quit request."
        case let .applicationQuitTimedOut(name):
            return "Timed out waiting for \(name) to quit."
        case .unrecognizedRunningConfiguration:
            return "A ChatGPT/Codex instance has an unrecognized or incomplete profile configuration. Close it manually before continuing."
        case let .duplicateRunningProfile(name):
            return "More than one ChatGPT/Codex process is using profile '\(name)'. Close the duplicate processes before continuing."
        case let .profileNotRunning(name):
            return "Profile '\(name)' is not currently running."
        case let .profileLaunchPending(name):
            return "A previous launch request for profile '\(name)' is still pending. Wait for it to finish or restart Codex Switcher before trying again."
        case let .applicationActivationFailed(name):
            return "The ChatGPT/Codex window for profile '\(name)' could not be focused."
        case let .processIdentityChanged(name):
            return "The process for profile '\(name)' changed while the operation was in progress. No action was taken on the replacement process."
        case let .applicationLaunchTimedOut(name):
            return "\(name) did not start with the requested profile."
        case let .applicationCleanupSkipped(name):
            return "\(name) did not start with the requested profile, and the returned process could not be proven safe to close. Inspect running instances manually."
        }
    }
}

final class CodexProfileManager: @unchecked Sendable {
    static let expectedAppBundleIdentifier = "com.openai.codex"
    static let runtimeDidChangeNotification = Notification.Name(
        "CodexProfileManagerRuntimeDidChange"
    )

    static let defaultAppCandidateURLs = [
        URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true),
        URL(fileURLWithPath: "/Applications/Codex.app", isDirectory: true),
    ]

    let profilesRootURL: URL
    let defaultHomeURL: URL
    let defaultUserDataURL: URL
    let appCandidateURLs: [URL]

    private let fileManager: FileManager
    private let quitTimeout: TimeInterval = 15
    private let launchTimeout: TimeInterval = 15
    private let lifecycleLock = NSLock()
    private var pendingLaunches: [String: PendingLaunch] = [:]

    private struct ManagedLaunchState {
        let appURL: URL
        let profile: CodexProfile?

        var identity: CodexProfileIdentity {
            if let profile {
                return .named(profile.name)
            }
            return .defaultProfile
        }
    }

    private struct ManagedRunningApplication {
        let application: NSRunningApplication
        let processIdentity: CodexProcessIdentity
        let state: ManagedLaunchState
    }

    private struct ApplicationDescriptor {
        let url: URL
        let identifier: String
        let name: String
        let executableURL: URL
    }

    private struct ProcessMetadata {
        let identity: CodexProcessIdentity
        let effectiveUID: uid_t
        let executableURL: URL
    }

    private struct PendingLaunch {
        let token: UUID
        let profileLock: AdvisoryFileLock
    }

    private final class AdvisoryFileLock: @unchecked Sendable {
        let descriptor: Int32

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        deinit {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }

    private struct OpenApplicationFailure: Error {
        let application: NSRunningApplication?
        let underlyingError: Error
    }

    private struct OpenApplicationCallbackTimedOut: Error {}

    struct ProcessSnapshot: Equatable {
        let arguments: [String]
        let environment: [String]
    }

    enum PathSelection: Equatable {
        case absent
        case path(String)
        case invalid
    }

    private final class OpenApplicationResultBox: @unchecked Sendable {
        private enum State {
            case pending
            case completed(application: NSRunningApplication?, error: Error?)
            case timedOut
        }

        private let lock = NSLock()
        private var state = State.pending

        @discardableResult
        func store(application: NSRunningApplication?, error: Error?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            switch state {
            case .pending:
                state = .completed(application: application, error: error)
                return false
            case .timedOut:
                return true
            case .completed:
                return false
            }
        }

        func load() -> (application: NSRunningApplication?, error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            guard case let .completed(application, error) = state else {
                return (nil, nil)
            }
            return (application, error)
        }

        /// Returns true when this call won the race and changed pending to timed out.
        func markTimedOut() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard case .pending = state else { return false }
            state = .timedOut
            return true
        }
    }

    init(
        fileManager: FileManager = .default,
        profilesRootURL: URL? = nil,
        defaultHomeURL: URL? = nil,
        defaultUserDataURL: URL? = nil,
        appCandidateURLs: [URL]? = nil
    ) {
        let userHome = fileManager.homeDirectoryForCurrentUser
        self.fileManager = fileManager
        self.profilesRootURL = profilesRootURL
            ?? userHome.appendingPathComponent(".codex-profiles", isDirectory: true)
        self.defaultHomeURL = defaultHomeURL
            ?? userHome.appendingPathComponent(".codex", isDirectory: true)
        self.defaultUserDataURL = defaultUserDataURL
            ?? userHome.appendingPathComponent("Library/Application Support/Codex", isDirectory: true)
        self.appCandidateURLs = appCandidateURLs ?? Self.discoveredAppCandidateURLs()
    }

    private static func discoveredAppCandidateURLs() -> [URL] {
        var candidates = defaultAppCandidateURLs
        if let discovered = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: expectedAppBundleIdentifier
        ) {
            let normalized = discovered.standardizedFileURL.resolvingSymlinksInPath()
            if !candidates.contains(where: {
                $0.standardizedFileURL.resolvingSymlinksInPath() == normalized
            }) {
                candidates.append(discovered)
            }
        }
        return candidates
    }

    func profiles() throws -> [CodexProfile] {
        try withLifecycleLock {
            try profilesUnlocked()
        }
    }

    private func profilesUnlocked() throws -> [CodexProfile] {
        try ensureProfilesRootExists()

        let contents = try fileManager.contentsOfDirectory(
            at: profilesRootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var result: [CodexProfile] = []
        for url in contents {
            guard let type = try fileType(at: url) else { continue }
            if type == .typeSymbolicLink {
                throw CodexProfileManagerError.unsafeSymbolicLink(url.path)
            }
            guard type == .typeDirectory else { continue }

            let name = url.lastPathComponent
            try validateProfileName(name)
            try secureExistingDirectory(url)

            let profile = CodexProfile(name: name, rootURL: url)
            try validateProfileDataDirectoryIfPresent(profile.homeURL)
            try validateProfileDataDirectoryIfPresent(profile.userDataURL)
            result.append(profile)
        }

        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func validateProfileName(_ name: String) throws {
        guard (1...64).contains(name.utf8.count),
              let first = name.utf8.first,
              isLowercaseASCIIAlphaNumeric(first),
              name.utf8.allSatisfy(isAllowedProfileNameByte)
        else {
            throw CodexProfileManagerError.invalidProfileName(name)
        }
    }

    @discardableResult
    func createProfile(named name: String) throws -> CodexProfile {
        try withLifecycleLock {
            try createProfileUnlocked(named: name)
        }
    }

    private func createProfileUnlocked(named name: String) throws -> CodexProfile {
        try validateProfileName(name)
        try ensureProfilesRootExists()

        let root = profilesRootURL.appendingPathComponent(name, isDirectory: true)
        let expectedParent = root.deletingLastPathComponent().standardizedFileURL
        guard expectedParent == profilesRootURL.standardizedFileURL else {
            throw CodexProfileManagerError.invalidProfileName(name)
        }

        let profile = CodexProfile(name: name, rootURL: root)
        try ensureSecureDirectory(profile.rootURL)
        try ensureSecureDirectory(profile.homeURL)
        try ensureSecureDirectory(profile.userDataURL)
        return profile
    }

    func resolveAppURL() throws -> URL {
        var firstInvalidBundleError: Error?

        for candidate in appCandidateURLs {
            guard try fileType(at: candidate) == .typeDirectory else { continue }

            do {
                return try applicationDescriptor(at: candidate).url
            } catch {
                firstInvalidBundleError = firstInvalidBundleError ?? error
            }
        }

        if let firstInvalidBundleError {
            throw firstInvalidBundleError
        }
        throw CodexProfileManagerError.codexAppMissing
    }

    func runningProfiles() throws -> [RunningCodexProfile] {
        try withLifecycleLock {
            try runningProfilesUnlocked()
        }
    }

    private func runningProfilesUnlocked() throws -> [RunningCodexProfile] {
        try classifiedManagedRunningApplications()
            .map { managed in
                RunningCodexProfile(
                    identity: managed.state.identity,
                    processIdentity: managed.processIdentity,
                    applicationURL: managed.state.appURL
                )
            }
            .sorted { lhs, rhs in
                let comparison = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
                if comparison == .orderedSame {
                    return lhs.processIdentifier < rhs.processIdentifier
                }
                return comparison == .orderedAscending
            }
    }

    /// Lifecycle calls block while AppKit starts or stops a process. Call them off the main thread.
    func launchProfileAlongside(named name: String) throws {
        try withLifecycleLock {
            try withCrossProcessLifecycleLocks(profileNames: [name]) { locks in
                guard let profileLock = locks[name] else {
                    throw CodexProfileManagerError.lifecycleOperationBusy
                }
                try launchProfileAlongsideUnlocked(
                    named: name,
                    profileLock: profileLock
                )
            }
        }
    }

    private func launchProfileAlongsideUnlocked(
        named name: String,
        profileLock: AdvisoryFileLock
    ) throws {
        try validateProfileName(name)
        guard pendingLaunches[name] == nil else {
            throw CodexProfileManagerError.profileLaunchPending(name)
        }
        let running = try classifiedManagedRunningApplications()
        if let existing = running.first(where: { $0.state.identity == .named(name) }) {
            try activate(existing, profileName: name)
            return
        }

        let profile = try createProfileUnlocked(named: name)
        let appURL = try resolveAppURL()
        let allowedExistingIdentities = Set(running.map(\.processIdentity))
        try launchApplication(
            at: appURL,
            profile: profile,
            profileLock: profileLock,
            allowedExistingIdentities: allowedExistingIdentities
        )
    }

    func focusProfile(named name: String) throws {
        try withLifecycleLock {
            try withCrossProcessLifecycleLocks(profileNames: [name]) { _ in
                try validateProfileName(name)
                let running = try classifiedManagedRunningApplications()
                guard let target = running.first(where: { $0.state.identity == .named(name) }) else {
                    throw CodexProfileManagerError.profileNotRunning(name)
                }
                try activate(target, profileName: name)
            }
        }
    }

    func quitProfile(named name: String) throws {
        try withLifecycleLock {
            try withCrossProcessLifecycleLocks(profileNames: [name]) { _ in
                try validateProfileName(name)
                let running = try classifiedManagedRunningApplications()
                guard let target = running.first(where: { $0.state.identity == .named(name) }) else {
                    throw CodexProfileManagerError.profileNotRunning(name)
                }
                try terminateManagedApplications([target])
            }
        }
    }

    func switchToProfile(named name: String) throws {
        try switchExclusively(to: name)
    }

    func switchExclusively(to name: String) throws {
        try withLifecycleLock {
            try validateProfileName(name)
            let lockNames = Set(try profilesUnlocked().map(\.name) + [name])
            try withCrossProcessLifecycleLocks(profileNames: Array(lockNames)) { locks in
                guard let targetLock = locks[name] else {
                    throw CodexProfileManagerError.lifecycleOperationBusy
                }
                try switchExclusivelyUnlocked(to: name, targetLock: targetLock)
            }
        }
    }

    private func switchExclusivelyUnlocked(
        to name: String,
        targetLock: AdvisoryFileLock
    ) throws {
        try launchProfileAlongsideUnlocked(named: name, profileLock: targetLock)

        let running = try classifiedManagedRunningApplications()
        guard let target = running.first(where: { $0.state.identity == .named(name) }) else {
            throw CodexProfileManagerError.profileNotRunning(name)
        }

        let others = running
            .filter {
                $0.processIdentity != target.processIdentity
                    && $0.state.identity != .defaultProfile
            }
        try terminateManagedApplications(others)
        try activate(target, profileName: name)
    }

    private func withLifecycleLock<T>(_ operation: () throws -> T) rethrows -> T {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return try operation()
    }

    private func withCrossProcessLifecycleLocks<T>(
        profileNames: [String],
        operation: ([String: AdvisoryFileLock]) throws -> T
    ) throws -> T {
        try ensureProfilesRootExists()
        let globalLock = try acquireAdvisoryLock(
            at: profilesRootURL.appendingPathComponent(".lifecycle.lock")
        )
        _ = globalLock

        var profileLocks: [String: AdvisoryFileLock] = [:]
        for name in Set(profileNames).sorted() {
            try validateProfileName(name)
            let lockURL = profilesRootURL.appendingPathComponent(".\(name).launch.lock")
            profileLocks[name] = try acquireAdvisoryLock(at: lockURL)
        }
        return try withExtendedLifetime(globalLock) {
            try operation(profileLocks)
        }
    }

    private func acquireAdvisoryLock(at url: URL) throws -> AdvisoryFileLock {
        try rejectSymbolicLinkIfPresent(at: url)

        let descriptor = url.path.withCString { path in
            Darwin.open(
                path,
                O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
                mode_t(0o600)
            )
        }
        guard descriptor >= 0 else {
            throw CodexProfileManagerError.unsafeLockFile(url.path)
        }

        var status = stat()
        guard fstat(descriptor, &status) == 0,
              (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              status.st_uid == geteuid(),
              status.st_nlink == 1,
              fchmod(descriptor, mode_t(0o600)) == 0
        else {
            close(descriptor)
            throw CodexProfileManagerError.unsafeLockFile(url.path)
        }

        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let lockError = errno
            close(descriptor)
            if lockError == EWOULDBLOCK || lockError == EAGAIN {
                throw CodexProfileManagerError.lifecycleOperationBusy
            }
            throw CodexProfileManagerError.unsafeLockFile(url.path)
        }
        return AdvisoryFileLock(descriptor: descriptor)
    }

    private func ensureProfilesRootExists() throws {
        do {
            try ensureSecureDirectory(profilesRootURL)
        } catch let error as CodexProfileManagerError {
            throw error
        } catch {
            throw CodexProfileManagerError.invalidProfilesDirectory
        }
    }

    private func ensureSecureDirectory(_ url: URL) throws {
        try rejectSymbolicLinkIfPresent(at: url)

        if let type = try fileType(at: url) {
            guard type == .typeDirectory else {
                throw CodexProfileManagerError.expectedDirectory(url.path)
            }
        } else {
            try fileManager.createDirectory(
                at: url,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }

        // Recheck after creation so a pre-existing or raced-in symlink is never accepted.
        try rejectSymbolicLinkIfPresent(at: url)
        try secureExistingDirectory(url)
    }

    private func secureExistingDirectory(_ url: URL) throws {
        guard try fileType(at: url) == .typeDirectory else {
            throw CodexProfileManagerError.expectedDirectory(url.path)
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func rejectSymbolicLinkIfPresent(at url: URL) throws {
        if try fileType(at: url) == .typeSymbolicLink {
            throw CodexProfileManagerError.unsafeSymbolicLink(url.path)
        }
    }

    private func validateProfileDataDirectoryIfPresent(_ url: URL) throws {
        guard let type = try fileType(at: url) else { return }
        if type == .typeSymbolicLink {
            throw CodexProfileManagerError.unsafeSymbolicLink(url.path)
        }
        guard type == .typeDirectory else {
            throw CodexProfileManagerError.expectedDirectory(url.path)
        }
    }

    private func fileType(at url: URL) throws -> FileAttributeType? {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            return attributes[.type] as? FileAttributeType
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code)
            {
                return nil
            }
            throw error
        }
    }

    private func applicationDescriptor(at appURL: URL) throws -> ApplicationDescriptor {
        guard let bundle = Bundle(url: appURL),
              let identifier = bundle.bundleIdentifier,
              identifier == Self.expectedAppBundleIdentifier,
              let executableURL = bundle.executableURL,
              try fileType(at: executableURL) == .typeRegular,
              fileManager.isExecutableFile(atPath: executableURL.path)
        else {
            throw CodexProfileManagerError.invalidApplicationBundle(appURL.path)
        }

        let contentsComponents = appURL
            .appendingPathComponent("Contents", isDirectory: true)
            .standardizedFileURL.pathComponents
        let executableComponents = executableURL.standardizedFileURL.pathComponents
        guard executableComponents.starts(with: contentsComponents) else {
            throw CodexProfileManagerError.invalidApplicationBundle(appURL.path)
        }

        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? appURL.deletingPathExtension().lastPathComponent
        return ApplicationDescriptor(
            url: appURL,
            identifier: identifier,
            name: name,
            executableURL: executableURL
        )
    }

    private func installedApplicationDescriptors() -> [ApplicationDescriptor] {
        appCandidateURLs.compactMap { candidate in
            guard (try? fileType(at: candidate)) == .typeDirectory else { return nil }
            return try? applicationDescriptor(at: candidate)
        }
    }

    private func managedRunningApplications() -> [NSRunningApplication] {
        var seenPIDs = Set<pid_t>()
        return NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.expectedAppBundleIdentifier
        )
        .filter { seenPIDs.insert($0.processIdentifier).inserted }
        .sorted { $0.processIdentifier < $1.processIdentifier }
    }

    private func classifiedManagedRunningApplications() throws -> [ManagedRunningApplication] {
        let knownProfiles = try profilesUnlocked()
        var seenIdentities = Set<CodexProfileIdentity>()
        var result: [ManagedRunningApplication] = []

        for application in managedRunningApplications() {
            guard let managed = managedRunningApplication(
                for: application,
                knownProfiles: knownProfiles
            ) else {
                throw CodexProfileManagerError.unrecognizedRunningConfiguration
            }
            guard seenIdentities.insert(managed.state.identity).inserted else {
                throw CodexProfileManagerError.duplicateRunningProfile(
                    managed.state.identity.displayName
                )
            }
            result.append(managed)
        }

        return result
    }

    private func managedRunningApplication(
        for application: NSRunningApplication,
        knownProfiles: [CodexProfile]
    ) -> ManagedRunningApplication? {
        guard let appURL = application.bundleURL,
              let descriptor = installedApplicationDescriptors().first(where: {
                  sameFileURL($0.url, appURL)
              }),
              let metadataBefore = processMetadata(for: application.processIdentifier),
              metadataBefore.effectiveUID == geteuid(),
              sameFileURL(metadataBefore.executableURL, descriptor.executableURL),
              let snapshot = processSnapshot(for: application.processIdentifier),
              let identity = profileIdentity(
                  in: snapshot,
                  profiles: knownProfiles,
                  requiresElectronUserDataPath: true
              ),
              let metadataAfter = processMetadata(for: application.processIdentifier),
              metadataAfter.identity == metadataBefore.identity,
              metadataAfter.effectiveUID == metadataBefore.effectiveUID,
              sameFileURL(metadataAfter.executableURL, metadataBefore.executableURL)
        else {
            return nil
        }

        let state: ManagedLaunchState
        switch identity {
        case .defaultProfile:
            state = ManagedLaunchState(appURL: appURL, profile: nil)
        case let .named(name):
            guard let profile = knownProfiles.first(where: { $0.name == name }) else { return nil }
            state = ManagedLaunchState(appURL: appURL, profile: profile)
        }

        return ManagedRunningApplication(
            application: application,
            processIdentity: metadataBefore.identity,
            state: state
        )
    }

    func profileIdentity(
        in snapshot: ProcessSnapshot,
        profiles knownProfiles: [CodexProfile],
        requiresElectronUserDataPath: Bool
    ) -> CodexProfileIdentity? {
        let userDataSelection = Self.userDataDirectorySelection(in: snapshot.arguments)
        let homeSelection = Self.codexHomeSelection(in: snapshot.environment)
        let electronSelection = Self.electronUserDataSelection(in: snapshot.environment)

        if selection(
            userDataSelection,
            matches: defaultUserDataURL,
            allowsAbsent: true
        ), selection(
            homeSelection,
            matches: defaultHomeURL,
            allowsAbsent: true
        ), selection(
            electronSelection,
            matches: defaultUserDataURL,
            allowsAbsent: true
        ) {
            return .defaultProfile
        }

        for profile in knownProfiles where selection(
            userDataSelection,
            matches: profile.userDataURL,
            allowsAbsent: false
        ) && selection(
            homeSelection,
            matches: profile.homeURL,
            allowsAbsent: false
        ) && selection(
            electronSelection,
            matches: profile.userDataURL,
            allowsAbsent: !requiresElectronUserDataPath
        ) {
            return .named(profile.name)
        }
        return nil
    }

    private func isCurrentManagedApplication(
        _ managed: ManagedRunningApplication
    ) -> Bool {
        let pid = managed.processIdentity.processIdentifier
        guard !managed.application.isTerminated,
              let descriptor = try? applicationDescriptor(at: managed.state.appURL),
              let metadataBefore = processMetadata(for: pid),
              metadataBefore.identity == managed.processIdentity,
              metadataBefore.effectiveUID == geteuid(),
              sameFileURL(metadataBefore.executableURL, descriptor.executableURL),
              let bundleURL = managed.application.bundleURL,
              sameFileURL(bundleURL, managed.state.appURL),
              let snapshot = processSnapshot(for: pid),
              profileIdentity(
                  in: snapshot,
                  profiles: managed.state.profile.map { [$0] } ?? [],
                  requiresElectronUserDataPath: true
              ) == managed.state.identity,
              let metadataAfter = processMetadata(for: pid),
              metadataAfter.identity == managed.processIdentity,
              metadataAfter.effectiveUID == metadataBefore.effectiveUID,
              sameFileURL(metadataAfter.executableURL, metadataBefore.executableURL)
        else {
            return false
        }
        return true
    }

    private func processMetadata(for pid: pid_t) -> ProcessMetadata? {
        var info = proc_bsdinfo()
        let infoSize = MemoryLayout<proc_bsdinfo>.stride
        let bytesWritten = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, pointer, Int32(infoSize))
        }
        guard bytesWritten == Int32(infoSize), info.pbi_pid == UInt32(pid) else {
            return nil
        }

        // libproc documents this buffer as four times MAXPATHLEN.
        var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX) * 4)
        let pathLength = pathBuffer.withUnsafeMutableBytes { bytes in
            proc_pidpath(pid, bytes.baseAddress, UInt32(bytes.count))
        }
        guard pathLength > 0 else { return nil }
        let executablePath = pathBuffer.withUnsafeBufferPointer { buffer -> String? in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return String(validatingCString: baseAddress)
        }
        guard let executablePath else { return nil }

        return ProcessMetadata(
            identity: CodexProcessIdentity(
                processIdentifier: pid,
                startTimeSeconds: info.pbi_start_tvsec,
                startTimeMicroseconds: info.pbi_start_tvusec
            ),
            effectiveUID: info.pbi_uid,
            executableURL: URL(fileURLWithPath: executablePath)
        )
    }

    private func sameFileURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath()
            == rhs.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func activate(
        _ managed: ManagedRunningApplication,
        profileName: String
    ) throws {
        guard isCurrentManagedApplication(managed) else {
            throw CodexProfileManagerError.processIdentityChanged(profileName)
        }
        guard managed.application.activate(options: [.activateAllWindows]) else {
            throw CodexProfileManagerError.applicationActivationFailed(profileName)
        }
    }

    private func terminateManagedApplications(
        _ applications: [ManagedRunningApplication]
    ) throws {
        guard !applications.isEmpty else { return }

        var applicationsToTerminate: [ManagedRunningApplication] = []
        for managed in applications {
            if managed.application.isTerminated {
                continue
            }
            guard let currentIdentity = processMetadata(
                for: managed.processIdentity.processIdentifier
            )?.identity else {
                // An unreadable process is indeterminate, not proof of exit.
                throw CodexProfileManagerError.processIdentityChanged(
                    managed.state.identity.displayName
                )
            }
            guard currentIdentity == managed.processIdentity else {
                // The original process exited and its PID may have been reused.
                continue
            }
            guard isCurrentManagedApplication(managed) else {
                throw CodexProfileManagerError.processIdentityChanged(
                    managed.state.identity.displayName
                )
            }
            applicationsToTerminate.append(managed)
        }

        // Validate the complete set before sending the first quit request so a
        // pre-existing mismatch cannot produce an avoidable partial switch.
        for managed in applicationsToTerminate {
            guard processMetadata(for: managed.processIdentity.processIdentifier)?.identity
                == managed.processIdentity,
                isCurrentManagedApplication(managed)
            else {
                throw CodexProfileManagerError.processIdentityChanged(
                    managed.state.identity.displayName
                )
            }
        }

        for managed in applicationsToTerminate {
            if !managed.application.terminate(),
               processMetadata(for: managed.processIdentity.processIdentifier)?.identity
                   == managed.processIdentity
            {
                throw CodexProfileManagerError.applicationQuitRejected(
                    managed.application.localizedName ?? "ChatGPT/Codex"
                )
            }
        }

        let deadline = Date().addingTimeInterval(quitTimeout)
        while Date() < deadline {
            if applicationsToTerminate.allSatisfy({ managed in
                originalProcessIsGone(managed)
            }) {
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        let remaining = applicationsToTerminate.first { managed in
            !originalProcessIsGone(managed)
        }
        throw CodexProfileManagerError.applicationQuitTimedOut(
            remaining?.application.localizedName ?? "ChatGPT/Codex"
        )
    }

    private func originalProcessIsGone(_ managed: ManagedRunningApplication) -> Bool {
        if managed.application.isTerminated {
            return true
        }
        guard let currentIdentity = processMetadata(
            for: managed.processIdentity.processIdentifier
        )?.identity else {
            return false
        }
        return currentIdentity != managed.processIdentity
    }

    private func launchApplication(
        at appURL: URL,
        profile: CodexProfile,
        profileLock: AdvisoryFileLock,
        allowedExistingIdentities: Set<CodexProcessIdentity> = []
    ) throws {
        let launchToken = UUID()
        pendingLaunches[profile.name] = PendingLaunch(
            token: launchToken,
            profileLock: profileLock
        )

        let application: NSRunningApplication
        do {
            application = try openApplication(
                at: appURL,
                arguments: ["--user-data-dir=\(profile.userDataURL.path)"],
                codexHomeURL: profile.homeURL,
                electronUserDataURL: profile.userDataURL
            ) { [weak self] lateApplication, lateError in
                self?.handleLateReturnedApplication(
                    lateApplication,
                    error: lateError,
                    launchToken: launchToken,
                    appURL: appURL,
                    profile: profile,
                    allowedExistingIdentities: allowedExistingIdentities
                )
            }
            clearPendingLaunch(named: profile.name, token: launchToken)
        } catch is OpenApplicationCallbackTimedOut {
            let name = (try? applicationDescriptor(at: appURL).name)
                ?? appURL.deletingPathExtension().lastPathComponent
            // Keep the token until the late callback resolves. A second launch of
            // this profile is blocked so two processes never share its data.
            throw CodexProfileManagerError.applicationLaunchTimedOut(name)
        } catch let failure as OpenApplicationFailure {
            clearPendingLaunch(named: profile.name, token: launchToken)
            guard let returnedApplication = failure.application else {
                throw failure.underlyingError
            }
            guard cleanUpReturnedApplicationIfSafe(
                returnedApplication,
                appURL: appURL,
                profile: profile,
                allowedExistingIdentities: allowedExistingIdentities
            ) else {
                let name = (try? applicationDescriptor(at: appURL).name)
                    ?? appURL.deletingPathExtension().lastPathComponent
                throw CodexProfileManagerError.applicationCleanupSkipped(name)
            }
            throw failure.underlyingError
        } catch {
            clearPendingLaunch(named: profile.name, token: launchToken)
            throw error
        }
        guard let launchedIdentity = waitForProcessIdentity(of: application) else {
            let name = (try? applicationDescriptor(at: appURL).name)
                ?? appURL.deletingPathExtension().lastPathComponent
            if application.isTerminated {
                throw CodexProfileManagerError.applicationLaunchTimedOut(name)
            }
            throw CodexProfileManagerError.applicationCleanupSkipped(name)
        }
        guard !allowedExistingIdentities.contains(launchedIdentity) else {
            throw CodexProfileManagerError.unrecognizedRunningConfiguration
        }

        do {
            try waitForApplication(
                application,
                at: appURL,
                profile: profile,
                launchedIdentity: launchedIdentity,
                allowedExistingIdentities: allowedExistingIdentities
            )
        } catch {
            let originalError = error
            guard safelyTerminateLaunchedApplication(
                application,
                processIdentity: launchedIdentity,
                appURL: appURL,
                profile: profile
            ) else {
                let name = (try? applicationDescriptor(at: appURL).name)
                    ?? appURL.deletingPathExtension().lastPathComponent
                throw CodexProfileManagerError.applicationCleanupSkipped(name)
            }
            throw originalError
        }
    }

    private func clearPendingLaunch(named name: String, token: UUID) {
        guard pendingLaunches[name]?.token == token else { return }
        pendingLaunches.removeValue(forKey: name)
    }

    private func waitForProcessIdentity(
        of application: NSRunningApplication
    ) -> CodexProcessIdentity? {
        let deadline = Date().addingTimeInterval(1)
        repeat {
            if let identity = processMetadata(for: application.processIdentifier)?.identity {
                return identity
            }
            if application.isTerminated {
                return nil
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return nil
    }

    private func cleanUpReturnedApplicationIfSafe(
        _ application: NSRunningApplication,
        appURL: URL,
        profile: CodexProfile,
        allowedExistingIdentities: Set<CodexProcessIdentity>
    ) -> Bool {
        guard let identity = processMetadata(for: application.processIdentifier)?.identity else {
            return application.isTerminated
        }
        guard !allowedExistingIdentities.contains(identity) else {
            // Launch Services returned a process that existed before this request.
            return true
        }
        return safelyTerminateLaunchedApplication(
            application,
            processIdentity: identity,
            appURL: appURL,
            profile: profile
        )
    }

    private func handleLateReturnedApplication(
        _ application: NSRunningApplication?,
        error: Error?,
        launchToken: UUID,
        appURL: URL,
        profile: CodexProfile,
        allowedExistingIdentities: Set<CodexProcessIdentity>
    ) {
        withLifecycleLock {
            guard pendingLaunches[profile.name]?.token == launchToken else { return }
            defer {
                clearPendingLaunch(named: profile.name, token: launchToken)
                NotificationCenter.default.post(
                    name: Self.runtimeDidChangeNotification,
                    object: self
                )
            }

            guard let application else {
                if let error {
                    NSLog("Codex Switcher late launch failed: \(error.localizedDescription)")
                }
                return
            }

            guard let identity = waitForProcessIdentity(of: application),
                  !allowedExistingIdentities.contains(identity)
            else {
                return
            }

            let managed = ManagedRunningApplication(
                application: application,
                processIdentity: identity,
                state: ManagedLaunchState(appURL: appURL, profile: profile)
            )
            if !isCurrentManagedApplication(managed) {
                NSLog(
                    "Codex Switcher received a late launch result whose profile identity could not be verified."
                )
            }
        }
    }

    private func safelyTerminateLaunchedApplication(
        _ application: NSRunningApplication,
        processIdentity: CodexProcessIdentity,
        appURL: URL,
        profile: CodexProfile
    ) -> Bool {
        if application.isTerminated {
            return true
        }
        guard let currentIdentity = processMetadata(
            for: processIdentity.processIdentifier
        )?.identity else {
            return false
        }
        guard currentIdentity == processIdentity else {
            // The original process exited and its PID may have been reused.
            return true
        }

        let managed = ManagedRunningApplication(
            application: application,
            processIdentity: processIdentity,
            state: ManagedLaunchState(appURL: appURL, profile: profile)
        )
        guard isCurrentManagedApplication(managed) else {
            return false
        }
        do {
            try terminateManagedApplications([managed])
            return true
        } catch {
            return false
        }
    }

    private func openApplication(
        at appURL: URL,
        arguments: [String],
        codexHomeURL: URL,
        electronUserDataURL: URL?,
        lateApplicationHandler: @escaping @Sendable (
            NSRunningApplication?,
            Error?
        ) -> Void
    ) throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        var environment = ["CODEX_HOME": codexHomeURL.path]
        if let electronUserDataURL {
            environment["CODEX_ELECTRON_USER_DATA_PATH"] = electronUserDataURL.path
        }
        configuration.environment = environment

        let resultBox = OpenApplicationResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration
        ) { application, error in
            let arrivedAfterTimeout = resultBox.store(
                application: application,
                error: error
            )
            if arrivedAfterTimeout {
                lateApplicationHandler(application, error)
            }
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + launchTimeout) != .success,
           resultBox.markTimedOut()
        {
            throw OpenApplicationCallbackTimedOut()
        }

        let result = resultBox.load()
        if let error = result.error {
            throw OpenApplicationFailure(
                application: result.application,
                underlyingError: error
            )
        }
        guard let application = result.application else {
            let name = (try? applicationDescriptor(at: appURL).name)
                ?? appURL.deletingPathExtension().lastPathComponent
            throw CodexProfileManagerError.applicationLaunchTimedOut(name)
        }
        return application
    }

    private func waitForApplication(
        _ application: NSRunningApplication,
        at appURL: URL,
        profile: CodexProfile,
        launchedIdentity: CodexProcessIdentity,
        allowedExistingIdentities: Set<CodexProcessIdentity>
    ) throws {
        let expectedAppURL = appURL.standardizedFileURL.resolvingSymlinksInPath()
        let expectedPID = launchedIdentity.processIdentifier
        let deadline = Date().addingTimeInterval(launchTimeout)
        var stableSince: Date?

        while Date() < deadline {
            guard processMetadata(for: expectedPID)?.identity == launchedIdentity else {
                break
            }

            if managedRunningApplications().contains(where: { running in
                guard let identity = processMetadata(
                    for: running.processIdentifier
                )?.identity else {
                    return running.processIdentifier != expectedPID
                }
                return identity != launchedIdentity
                    && !allowedExistingIdentities.contains(identity)
            }) {
                throw CodexProfileManagerError.unrecognizedRunningConfiguration
            }

            let snapshot = processSnapshot(for: expectedPID)
            let bundleMatches = application.bundleURL?
                .standardizedFileURL.resolvingSymlinksInPath() == expectedAppURL
            let configurationMatches: Bool
            if let snapshot {
                configurationMatches = selection(
                    Self.userDataDirectorySelection(in: snapshot.arguments),
                    matches: profile.userDataURL,
                    allowsAbsent: false
                ) && selection(
                    Self.codexHomeSelection(in: snapshot.environment),
                    matches: profile.homeURL,
                    allowsAbsent: false
                ) && selection(
                    Self.electronUserDataSelection(in: snapshot.environment),
                    matches: profile.userDataURL,
                    allowsAbsent: false
                )
            } else {
                configurationMatches = false
            }

            if bundleMatches,
               application.isFinishedLaunching,
               configurationMatches
            {
                if let stableSince,
                   Date().timeIntervalSince(stableSince) >= 0.5
                {
                    let inventory = try classifiedManagedRunningApplications()
                    guard inventory.contains(where: { managed in
                        managed.processIdentity == launchedIdentity
                            && managed.state.identity == .named(profile.name)
                    }) else {
                        throw CodexProfileManagerError.unrecognizedRunningConfiguration
                    }
                    return
                }
                stableSince = stableSince ?? Date()
            } else {
                stableSince = nil
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        let name = (try? applicationDescriptor(at: appURL).name)
            ?? appURL.deletingPathExtension().lastPathComponent
        throw CodexProfileManagerError.applicationLaunchTimedOut(name)
    }

    private func processSnapshot(for pid: pid_t) -> ProcessSnapshot? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: size)
        let status = buffer.withUnsafeMutableBytes { bytes in
            sysctl(&mib, u_int(mib.count), bytes.baseAddress, &size, nil, 0)
        }
        guard status == 0, size <= buffer.count else { return nil }
        if size < buffer.count {
            buffer.removeSubrange(size..<buffer.count)
        }
        return Self.parseProcessSnapshotBuffer(buffer)
    }

    static func parseProcessSnapshotBuffer(_ buffer: [UInt8]) -> ProcessSnapshot? {
        guard buffer.count >= MemoryLayout<Int32>.size else { return nil }

        var argumentCount: Int32 = 0
        withUnsafeMutableBytes(of: &argumentCount) { countBytes in
            countBytes.copyBytes(from: buffer.prefix(MemoryLayout<Int32>.size))
        }
        guard argumentCount > 0, argumentCount < 4_096 else { return nil }

        var index = MemoryLayout<Int32>.size
        while index < buffer.count, buffer[index] != 0 {
            index += 1
        }
        guard index < buffer.count else { return nil }
        while index < buffer.count, buffer[index] == 0 {
            index += 1
        }

        var arguments: [String] = []
        arguments.reserveCapacity(Int(argumentCount))
        for _ in 0..<Int(argumentCount) {
            guard index < buffer.count else { return nil }
            let start = index
            while index < buffer.count, buffer[index] != 0 {
                index += 1
            }
            guard index < buffer.count else { return nil }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }

        var environment: [String] = []
        while index < buffer.count, buffer[index] != 0 {
            let start = index
            while index < buffer.count, buffer[index] != 0 {
                index += 1
            }
            guard index < buffer.count else { return nil }
            environment.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return ProcessSnapshot(arguments: arguments, environment: environment)
    }

    static func parseProcessArgumentsBuffer(_ buffer: [UInt8]) -> [String]? {
        parseProcessSnapshotBuffer(buffer)?.arguments
    }

    static func userDataDirectorySelection(in arguments: [String]) -> PathSelection {
        var values: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("--user-data-dir=") {
                values.append(String(argument.dropFirst("--user-data-dir=".count)))
                index += 1
            } else if argument == "--user-data-dir" {
                guard arguments.indices.contains(index + 1) else { return .invalid }
                values.append(arguments[index + 1])
                index += 2
            } else {
                index += 1
            }
        }

        guard !values.isEmpty else { return .absent }
        guard values.count == 1, let value = values.first, !value.isEmpty else {
            return .invalid
        }
        return .path(value)
    }

    static func codexHomeSelection(in environment: [String]) -> PathSelection {
        environmentPathSelection(named: "CODEX_HOME", in: environment)
    }

    static func electronUserDataSelection(in environment: [String]) -> PathSelection {
        environmentPathSelection(named: "CODEX_ELECTRON_USER_DATA_PATH", in: environment)
    }

    private static func environmentPathSelection(
        named variableName: String,
        in environment: [String]
    ) -> PathSelection {
        let prefix = "\(variableName)="
        let values = environment.compactMap { entry -> String? in
            if entry == variableName {
                return ""
            }
            guard entry.hasPrefix(prefix) else { return nil }
            return String(entry.dropFirst(prefix.count))
        }

        guard !values.isEmpty else { return .absent }
        guard values.count == 1, let value = values.first, !value.isEmpty else {
            return .invalid
        }
        return .path(value)
    }

    private func selection(
        _ selection: PathSelection,
        matches expectedURL: URL,
        allowsAbsent: Bool
    ) -> Bool {
        switch selection {
        case .absent:
            return allowsAbsent
        case let .path(path):
            return normalizedPath(path) == expectedURL.standardizedFileURL.path
        case .invalid:
            return false
        }
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func isLowercaseASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
        (byte >= Character("a").asciiValue! && byte <= Character("z").asciiValue!)
            || (byte >= Character("0").asciiValue! && byte <= Character("9").asciiValue!)
    }

    private func isAllowedProfileNameByte(_ byte: UInt8) -> Bool {
        isLowercaseASCIIAlphaNumeric(byte)
            || byte == Character(".").asciiValue!
            || byte == Character("_").asciiValue!
            || byte == Character("-").asciiValue!
    }
}
