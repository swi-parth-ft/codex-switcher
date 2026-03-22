import Foundation

enum ShellError: LocalizedError {
    case commandFailed(String, Int32, String)

    var errorDescription: String? {
        switch self {
        case let .commandFailed(command, status, output):
            return "Command failed (\(status)): \(command)\n\(output)"
        }
    }
}

enum Shell {
    @discardableResult
    static func run(_ launchPath: String, _ arguments: [String] = []) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let combined = [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")

        guard process.terminationStatus == 0 else {
            throw ShellError.commandFailed(([launchPath] + arguments).joined(separator: " "), process.terminationStatus, combined)
        }

        return combined
    }

    static func runBestEffort(_ launchPath: String, _ arguments: [String] = []) -> String {
        do {
            return try run(launchPath, arguments)
        } catch {
            return error.localizedDescription
        }
    }
}
