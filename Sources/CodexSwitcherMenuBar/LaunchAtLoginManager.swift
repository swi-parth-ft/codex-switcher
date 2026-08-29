import Foundation

enum LaunchAtLoginManagerError: LocalizedError {
    case notRunningFromAppBundle(URL)

    var errorDescription: String? {
        switch self {
        case let .notRunningFromAppBundle(url):
            return "Launch at login can only be enabled from the built Codex Switcher app (current path: \(url.path))."
        }
    }
}

final class LaunchAtLoginManager {
    private let label = "com.codex.switcher.menubar"
    private let logDirName = "CodexSwitcherMenuBar"

    private var serviceTarget: String {
        "gui/\(getuid())/\(label)"
    }

    var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    var appURL: URL {
        Bundle.main.bundleURL.standardizedFileURL
    }

    var isInstalled: Bool {
        (try? Shell.run("/bin/launchctl", ["print", serviceTarget])) != nil
    }

    func install() throws {
        let currentAppURL = appURL
        guard currentAppURL.pathExtension == "app",
              FileManager.default.fileExists(atPath: currentAppURL.path)
        else {
            throw LaunchAtLoginManagerError.notRunningFromAppBundle(currentAppURL)
        }

        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
            .appendingPathComponent(logDirName, isDirectory: true)

        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.createDirectory(
            at: logsDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let plist: [String: Any] = [
            "Label": label,
            "LimitLoadToSessionType": ["Aqua"],
            "ProgramArguments": ["/usr/bin/open", currentAppURL.path],
            "RunAtLoad": true,
            "StandardOutPath": logsDir.appendingPathComponent("launchagent.log").path,
            "StandardErrorPath": logsDir.appendingPathComponent("launchagent.error.log").path,
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: plistURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plistURL.path)

        do {
            try Shell.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plistURL.path])
            try Shell.run("/bin/launchctl", ["enable", serviceTarget])
        } catch {
            _ = Shell.runBestEffort("/bin/launchctl", ["bootout", serviceTarget])
            try? FileManager.default.removeItem(at: plistURL)
            throw error
        }
    }

    func uninstall() throws {
        if isInstalled {
            try Shell.run("/bin/launchctl", ["bootout", serviceTarget])
        }
        if FileManager.default.fileExists(atPath: plistURL.path) {
            try FileManager.default.removeItem(at: plistURL)
        }
    }
}
