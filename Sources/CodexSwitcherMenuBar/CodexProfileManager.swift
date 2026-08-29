import AppKit
import Darwin
import Foundation

struct CodexProfile: Hashable {
    let name: String
    let rootURL: URL

    var homeURL: URL { rootURL.appendingPathComponent("home", isDirectory: true) }
    var userDataURL: URL { rootURL.appendingPathComponent("electron-user-data", isDirectory: true) }
}

enum CodexProfileManagerError: LocalizedError {
    case codexAppMissing
    case invalidApplicationBundle(String)
    case invalidProfileName(String)
    case invalidProfilesDirectory
    case unsafeSymbolicLink(String)
    case expectedDirectory(String)
    case applicationQuitRejected(String)
    case applicationQuitTimedOut(String)
    case unrecognizedRunningConfiguration
    case applicationLaunchTimedOut(String)
    case applicationRollbackFailed(original: String, rollback: String)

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
        case let .applicationQuitRejected(name):
            return "\(name) refused the quit request."
        case let .applicationQuitTimedOut(name):
            return "Timed out waiting for \(name) to quit. No new instance was launched."
        case .unrecognizedRunningConfiguration:
            return "Multiple ChatGPT/Codex instances are running, or the running instance uses an unrecognized data directory. Close them manually before switching profiles."
        case let .applicationLaunchTimedOut(name):
            return "\(name) did not start with the requested profile."
        case let .applicationRollbackFailed(original, rollback):
            return "Profile switch failed: \(original) Restoring the previous app state also failed: \(rollback)"
        }
    }
}

final class CodexProfileManager: @unchecked Sendable {
    static let expectedAppBundleIdentifier = "com.openai.codex"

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

    private struct ManagedLaunchState {
        let appURL: URL
        let profile: CodexProfile?
    }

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
        private let lock = NSLock()
        private var application: NSRunningApplication?
        private var error: Error?

        func store(application: NSRunningApplication?, error: Error?) {
            lock.lock()
            self.application = application
            self.error = error
            lock.unlock()
        }

        func load() -> (application: NSRunningApplication?, error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            return (application, error)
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

    func currentRunningProfileName() -> String? {
        guard let profiles = try? profiles(), !profiles.isEmpty else { return nil }

        for application in managedRunningApplications() {
            guard let snapshot = processSnapshot(for: application.processIdentifier),
                  case let .path(userDataPath) = Self.userDataDirectorySelection(in: snapshot.arguments),
                  case let .path(codexHomePath) = Self.codexHomeSelection(in: snapshot.environment)
            else {
                continue
            }
            for profile in profiles {
                if normalizedPath(userDataPath) == profile.userDataURL.standardizedFileURL.path,
                   normalizedPath(codexHomePath) == profile.homeURL.standardizedFileURL.path
                {
                    return profile.name
                }
            }
        }
        return nil
    }

    func defaultCodexIsRunning() -> Bool {
        for application in managedRunningApplications() {
            guard let snapshot = processSnapshot(for: application.processIdentifier) else { continue }
            if selection(
                Self.userDataDirectorySelection(in: snapshot.arguments),
                matches: defaultUserDataURL,
                allowsAbsent: true
            ), selection(
                Self.codexHomeSelection(in: snapshot.environment),
                matches: defaultHomeURL,
                allowsAbsent: true
            ) {
                return true
            }
        }
        return false
    }

    func switchToProfile(named name: String) throws {
        let runningApplications = managedRunningApplications()
        let previousState = currentManagedLaunchState(in: runningApplications)
        if runningApplications.count > 1
            || (!runningApplications.isEmpty && previousState == nil)
        {
            throw CodexProfileManagerError.unrecognizedRunningConfiguration
        }
        let appURL = try resolveAppURL()
        let profile = try createProfile(named: name)
        try terminateManagedApplications(runningApplications)

        do {
            guard managedRunningApplications().isEmpty else {
                throw CodexProfileManagerError.unrecognizedRunningConfiguration
            }
            try launchApplication(at: appURL, profile: profile)
        } catch {
            let originalError = error
            if let previousState {
                do {
                    try restoreApplication(previousState)
                } catch {
                    throw CodexProfileManagerError.applicationRollbackFailed(
                        original: originalError.localizedDescription,
                        rollback: error.localizedDescription
                    )
                }
            }
            throw originalError
        }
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

    private func applicationDescriptor(at appURL: URL) throws -> (url: URL, identifier: String, name: String) {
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
        return (appURL, identifier, name)
    }

    private func installedApplicationDescriptors() -> [(url: URL, identifier: String, name: String)] {
        appCandidateURLs.compactMap { candidate in
            guard (try? fileType(at: candidate)) == .typeDirectory else { return nil }
            return try? applicationDescriptor(at: candidate)
        }
    }

    private func managedRunningApplications() -> [NSRunningApplication] {
        var seenPIDs = Set<pid_t>()
        var result: [NSRunningApplication] = []

        for descriptor in installedApplicationDescriptors() {
            let expectedURL = descriptor.url.standardizedFileURL.resolvingSymlinksInPath()
            for application in NSRunningApplication.runningApplications(withBundleIdentifier: descriptor.identifier) {
                guard let bundleURL = application.bundleURL,
                      bundleURL.standardizedFileURL.resolvingSymlinksInPath() == expectedURL,
                      seenPIDs.insert(application.processIdentifier).inserted
                else {
                    continue
                }
                result.append(application)
            }
        }

        return result.sorted { $0.processIdentifier < $1.processIdentifier }
    }

    private func currentManagedLaunchState(
        in applications: [NSRunningApplication]
    ) -> ManagedLaunchState? {
        let knownProfiles = (try? profiles()) ?? []

        for application in applications {
            guard let appURL = application.bundleURL,
                  let snapshot = processSnapshot(for: application.processIdentifier)
            else {
                continue
            }

            let userDataSelection = Self.userDataDirectorySelection(in: snapshot.arguments)
            let homeSelection = Self.codexHomeSelection(in: snapshot.environment)
            if selection(
                userDataSelection,
                matches: defaultUserDataURL,
                allowsAbsent: true
            ), selection(
                homeSelection,
                matches: defaultHomeURL,
                allowsAbsent: true
            ) {
                return ManagedLaunchState(appURL: appURL, profile: nil)
            }

            guard case let .path(userDataPath) = userDataSelection,
                  case let .path(codexHomePath) = homeSelection
            else {
                continue
            }
            let normalizedUserDataPath = normalizedPath(userDataPath)
            let normalizedCodexHomePath = normalizedPath(codexHomePath)
            if let profile = knownProfiles.first(where: {
                $0.userDataURL.standardizedFileURL.path == normalizedUserDataPath
                    && $0.homeURL.standardizedFileURL.path == normalizedCodexHomePath
            }) {
                return ManagedLaunchState(appURL: appURL, profile: profile)
            }
        }

        return nil
    }

    private func terminateManagedApplications(
        _ applications: [NSRunningApplication]
    ) throws {
        guard !applications.isEmpty else { return }

        for application in applications where !application.isTerminated {
            if !application.terminate(), !application.isTerminated {
                throw CodexProfileManagerError.applicationQuitRejected(
                    application.localizedName ?? "ChatGPT/Codex"
                )
            }
        }

        let deadline = Date().addingTimeInterval(quitTimeout)
        while Date() < deadline {
            if applications.allSatisfy(\.isTerminated) {
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        let remaining = applications.first { !$0.isTerminated }
        throw CodexProfileManagerError.applicationQuitTimedOut(
            remaining?.localizedName ?? "ChatGPT/Codex"
        )
    }

    private func launchApplication(at appURL: URL, profile: CodexProfile) throws {
        let application = try openApplication(
            at: appURL,
            arguments: ["--user-data-dir=\(profile.userDataURL.path)"],
            codexHomeURL: profile.homeURL
        )
        do {
            try waitForApplication(application, at: appURL, profile: profile)
        } catch {
            try? terminateManagedApplications([application])
            throw error
        }
    }

    private func launchDefaultApplication(at appURL: URL) throws {
        let application = try openApplication(
            at: appURL,
            arguments: [],
            codexHomeURL: defaultHomeURL
        )
        do {
            try waitForApplication(application, at: appURL, profile: nil)
        } catch {
            try? terminateManagedApplications([application])
            throw error
        }
    }

    private func restoreApplication(_ state: ManagedLaunchState) throws {
        guard managedRunningApplications().isEmpty else {
            throw CodexProfileManagerError.unrecognizedRunningConfiguration
        }
        if let profile = state.profile {
            let restoredProfile = try createProfile(named: profile.name)
            try launchApplication(at: state.appURL, profile: restoredProfile)
        } else {
            try launchDefaultApplication(at: state.appURL)
        }
    }

    private func openApplication(
        at appURL: URL,
        arguments: [String],
        codexHomeURL: URL
    ) throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        configuration.environment = ["CODEX_HOME": codexHomeURL.path]

        let resultBox = OpenApplicationResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration
        ) { application, error in
            resultBox.store(application: application, error: error)
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + launchTimeout) == .success else {
            let name = (try? applicationDescriptor(at: appURL).name)
                ?? appURL.deletingPathExtension().lastPathComponent
            throw CodexProfileManagerError.applicationLaunchTimedOut(name)
        }

        let result = resultBox.load()
        if let error = result.error {
            if let application = result.application {
                try? terminateManagedApplications([application])
            }
            throw error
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
        profile: CodexProfile?
    ) throws {
        let expectedAppURL = appURL.standardizedFileURL.resolvingSymlinksInPath()
        let expectedPID = application.processIdentifier
        let deadline = Date().addingTimeInterval(launchTimeout)
        var stableSince: Date?

        while Date() < deadline {
            if application.isTerminated {
                break
            }

            if managedRunningApplications().contains(where: {
                $0.processIdentifier != expectedPID
            }) {
                throw CodexProfileManagerError.unrecognizedRunningConfiguration
            }

            let snapshot = processSnapshot(for: expectedPID)
            let bundleMatches = application.bundleURL?
                .standardizedFileURL.resolvingSymlinksInPath() == expectedAppURL
            let configurationMatches: Bool
            if let snapshot, let profile {
                configurationMatches = selection(
                    Self.userDataDirectorySelection(in: snapshot.arguments),
                    matches: profile.userDataURL,
                    allowsAbsent: false
                ) && selection(
                    Self.codexHomeSelection(in: snapshot.environment),
                    matches: profile.homeURL,
                    allowsAbsent: false
                )
            } else if let snapshot {
                configurationMatches = selection(
                    Self.userDataDirectorySelection(in: snapshot.arguments),
                    matches: defaultUserDataURL,
                    allowsAbsent: true
                ) && selection(
                    Self.codexHomeSelection(in: snapshot.environment),
                    matches: defaultHomeURL,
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
        let prefix = "CODEX_HOME="
        let values = environment.compactMap { entry -> String? in
            if entry == "CODEX_HOME" {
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
