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

        // A single merged pipe preserves useful diagnostics and, importantly, is
        // drained while the child is running so a full pipe cannot deadlock it.
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        try process.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: outputData, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ShellError.commandFailed(
                ([launchPath] + arguments).joined(separator: " "),
                process.terminationStatus,
                output
            )
        }

        return output
    }

    static func runBestEffort(_ launchPath: String, _ arguments: [String] = []) -> String {
        do {
            return try run(launchPath, arguments)
        } catch {
            return error.localizedDescription
        }
    }
}
