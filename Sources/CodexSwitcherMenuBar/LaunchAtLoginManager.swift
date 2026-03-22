import Foundation

final class LaunchAtLoginManager {
    private let label = "com.codex.switcher.menubar"
    private let logDirName = "CodexSwitcherMenuBar"
    private let installRootURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Applications", isDirectory: true)
        .appendingPathComponent("Codex Switcher.app", isDirectory: true)

    var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    var appURL: URL {
        installRootURL
    }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    func install() throws {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
            .appendingPathComponent(logDirName, isDirectory: true)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(label)</string>
          <key>LimitLoadToSessionType</key>
          <array>
            <string>Aqua</string>
          </array>
          <key>ProgramArguments</key>
          <array>
            <string>/usr/bin/open</string>
            <string>\(appURL.path)</string>
          </array>
          <key>RunAtLoad</key>
          <true/>
          <key>StandardOutPath</key>
          <string>\(logsDir.appendingPathComponent("launchagent.log").path)</string>
          <key>StandardErrorPath</key>
          <string>\(logsDir.appendingPathComponent("launchagent.error.log").path)</string>
        </dict>
        </plist>
        """

        try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        _ = Shell.runBestEffort("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        _ = Shell.runBestEffort("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plistURL.path])
        _ = Shell.runBestEffort("/bin/launchctl", ["enable", "gui/\(getuid())/\(label)"])
    }

    func uninstall() {
        _ = Shell.runBestEffort("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }
}
