import Foundation

struct CodexProfile: Hashable {
    let name: String
    let rootURL: URL

    var homeURL: URL { rootURL.appendingPathComponent("home", isDirectory: true) }
    var userDataURL: URL { rootURL.appendingPathComponent("electron-user-data", isDirectory: true) }
}

enum CodexProfileManagerError: LocalizedError {
    case codexAppMissing
    case invalidProfilesDirectory

    var errorDescription: String? {
        switch self {
        case .codexAppMissing:
            return "Codex.app was not found in /Applications."
        case .invalidProfilesDirectory:
            return "The profiles directory is missing."
        }
    }
}

final class CodexProfileManager: @unchecked Sendable {
    let appURL = URL(fileURLWithPath: "/Applications/Codex.app", isDirectory: true)
    let defaultHomeURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    let defaultUserDataURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Codex", isDirectory: true)

    var profilesRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex-profiles", isDirectory: true)
    }

    func profiles() throws -> [CodexProfile] {
        let root = profilesRootURL
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw CodexProfileManagerError.invalidProfilesDirectory
        }

        let contents = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        return contents
            .filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .map { CodexProfile(name: $0.lastPathComponent, rootURL: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func currentRunningProfileName() -> String? {
        let output = Shell.runBestEffort("/bin/ps", ["-axo", "pid=,command="])
        let lines = output.split(separator: "\n")
        for line in lines {
            let text = String(line)
            guard text.contains("/Applications/Codex.app/Contents/MacOS/Codex") else { continue }
            guard let range = text.range(of: "--user-data-dir=") else { continue }
            let value = String(text[range.upperBound...]).split(separator: " ").first.map(String.init) ?? ""
            let url = URL(fileURLWithPath: value)
            let parts = url.pathComponents
            if let index = parts.firstIndex(of: ".codex-profiles"), parts.indices.contains(index + 1) {
                return parts[index + 1]
            }
        }
        return nil
    }

    func defaultCodexIsRunning() -> Bool {
        let output = Shell.runBestEffort("/bin/ps", ["-axo", "command="])
        return output.contains("/Applications/Codex.app/Contents/MacOS/Codex")
            && output.contains(defaultUserDataURL.path)
    }

    func switchToProfile(named name: String) throws {
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw CodexProfileManagerError.codexAppMissing
        }

        let profile = CodexProfile(name: name, rootURL: profilesRootURL.appendingPathComponent(name, isDirectory: true))
        try ensureProfileExists(profile)
        try terminateCodex()
        try seedProfileIfNeeded(profile)
        try launchCodex(profile)
    }

    private func ensureProfileExists(_ profile: CodexProfile) throws {
        try FileManager.default.createDirectory(at: profile.homeURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: profile.userDataURL, withIntermediateDirectories: true)
    }

    private func terminateCodex() throws {
        _ = Shell.runBestEffort("/usr/bin/osascript", ["-e", "tell application \"Codex\" to quit"])

        for _ in 0..<15 {
            let output = Shell.runBestEffort("/bin/ps", ["-axo", "command="])
            if !output.contains("/Applications/Codex.app/Contents/MacOS/Codex") {
                return
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private func seedProfileIfNeeded(_ profile: CodexProfile) throws {
        try bootstrapAuthFilesIfMissing(profile)
        try importLocalStateIfNeeded(profile)
    }

    private func bootstrapAuthFilesIfMissing(_ profile: CodexProfile) throws {
        for name in ["auth.json", "config.toml", "version.json", "AGENTS.md"] {
            let src = defaultHomeURL.appendingPathComponent(name)
            let dst = profile.homeURL.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path) {
                try copyReplacing(source: src, destination: dst)
            }
        }
    }

    private func importLocalStateIfNeeded(_ profile: CodexProfile) throws {
        let marker = profile.homeURL.appendingPathComponent("session_index.jsonl")
        let sessionsDir = profile.homeURL.appendingPathComponent("sessions", isDirectory: true)
        if FileManager.default.fileExists(atPath: marker.path) || FileManager.default.fileExists(atPath: sessionsDir.path) {
            return
        }

        for relativePath in [".codex-global-state.json", "session_index.jsonl", "sessions", "archived_sessions", "history.jsonl", "worktrees"] {
            let src = defaultHomeURL.appendingPathComponent(relativePath)
            let dst = profile.homeURL.appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: src.path) {
                try copyReplacing(source: src, destination: dst)
            }
        }
    }

    private func launchCodex(_ profile: CodexProfile) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "CODEX_HOME=\(profile.homeURL.path)",
            "/usr/bin/open",
            "-n",
            "-a",
            appURL.path,
            "--args",
            "--user-data-dir=\(profile.userDataURL.path)",
        ]
        try process.run()
    }

    private func copyReplacing(source: URL, destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}
