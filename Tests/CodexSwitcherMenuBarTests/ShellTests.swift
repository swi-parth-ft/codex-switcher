import Testing
@testable import CodexSwitcherMenuBar

@Suite("Shell process runner")
struct ShellTests {
    @Test("Large child output is drained without filling the pipe")
    func drainsLargeOutput() throws {
        let output = try Shell.run("/usr/bin/jot", ["-b", "payload", "100000"])

        #expect(output.hasPrefix("payload\n"))
        #expect(output.utf8.count == 800_000)
    }
}
