import Foundation
import ProcessSupport
import Testing

/// The executor every index-store build and toolchain probe goes through (ADR-0004): a deadline, a cap on what it keeps,
/// a scrubbed environment.
@Suite struct BoundedProcessTests {
    private let environment = BoundedProcess.scrubbedEnvironment(source: ProcessInfo.processInfo.environment)

    @Test func `a child's exit status and both outputs are returned`() async throws {
        let result = try await BoundedProcess.run(
            "/bin/sh",
            ["-c", "echo out; echo err >&2; exit 3"],
            environment: environment
        )
        #expect(result.exitStatus == 3)
        #expect(!result.succeeded)
        #expect(result.standardOutputText == "out\n")
        #expect(result.standardErrorText == "err\n")
        #expect(!result.outputTruncated)
    }

    @Test func `a child past its deadline is terminated and the run says so`() async {
        let start = ContinuousClock.now
        await #expect(throws: BoundedProcess.Failure.timedOut(executable: "/bin/sleep", after: .milliseconds(300))) {
            try await BoundedProcess.run("/bin/sleep", ["30"], environment: environment, timeout: .milliseconds(300))
        }
        // Half the child's 30 s sleep: the deadline ended it, with room for a busy runner.
        #expect(ContinuousClock.now - start < .seconds(15))
    }

    @Test func `a child that ignores the termination signal is killed`() async {
        let start = ContinuousClock.now
        await #expect(throws: BoundedProcess.Failure.timedOut(executable: "/bin/sh", after: .milliseconds(300))) {
            try await BoundedProcess.run(
                "/bin/sh",
                ["-c", "trap '' TERM; sleep 30"],
                environment: environment,
                timeout: .milliseconds(300)
            )
        }
        // Both shutdown phases are bounded: the group stop and swift-subprocess teardown can each use
        // terminationGrace. Allow a busy runner's scheduling headroom (it took over 6 s at load average 100),
        // but never the child's 30-second sleep.
        let shutdownBudget = BoundedProcess.terminationGrace * 2 + .seconds(11)
        #expect(ContinuousClock.now - start < shutdownBudget)
    }

    /// A child's own children go with it, even one that ignores the termination signal (an ignored signal is inherited
    /// across `exec`): a build that times out leaves no compiler running.
    @Test func `a child's own children are terminated with it`() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "grandchild-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: marker) }
        await #expect(throws: BoundedProcess.Failure.timedOut(executable: "/bin/sh", after: .milliseconds(500))) {
            try await BoundedProcess.run(
                "/bin/sh",
                ["-c", "trap '' TERM; sleep 30 & echo $! > '\(marker)'; wait"],
                environment: environment,
                timeout: .milliseconds(500)
            )
        }
        let pid = try #require(
            Int32(String(contentsOfFile: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        try await Task.sleep(for: .milliseconds(200))
        #expect(!Self.isRunning(pid), "the grandchild \(pid) is still running")
        kill(pid, SIGKILL)
    }

    /// Whether `pid` runs. A killed process whose parent has gone is a zombie until an init reaps it, and a CI container
    /// without one never does; `kill(pid, 0)` still finds a zombie, so on Linux its state in `/proc` decides.
    private static func isRunning(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        #if os(Linux)
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                let close = stat.lastIndex(of: ")")
            else { return false }
            return stat[stat.index(after: close)...].trimmingCharacters(in: .whitespaces).first != "Z"
        #else
            return true
        #endif
    }

    /// A megabyte through a pipe whose reader keeps only 4 KiB: the child must still finish, not block on a full pipe.
    @Test func `output past the limit is read and dropped, and the child still finishes`() async throws {
        let result = try await BoundedProcess.run(
            "/bin/sh",
            ["-c", "head -c 1048576 /dev/zero; head -c 1048576 /dev/zero >&2"],
            environment: environment,
            timeout: .seconds(20),
            outputLimit: 4096
        )
        #expect(result.succeeded)
        #expect(result.standardOutput.count == 4096)
        #expect(result.standardError.count == 4096)
        #expect(result.outputTruncated)
    }

    @Test func `the environment keeps the allowed variables and the overrides, nothing else`() async throws {
        let source = [
            "PATH": "/usr/bin:/bin", "HOME": "/Users/x", "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
            "SHELL": "/bin/zsh",
            "DEVELOPER_DIR": "/Applications/Xcode.app", "LANG": "C",
        ]
        let scrubbed = BoundedProcess.scrubbedEnvironment(
            overrides: ["DEVELOPER_DIR": "/Xcode-beta.app"],
            source: source
        )
        #expect(
            scrubbed == ["PATH": "/usr/bin:/bin", "HOME": "/Users/x", "LANG": "C", "DEVELOPER_DIR": "/Xcode-beta.app"]
        )
        let result = try await BoundedProcess.run("/usr/bin/env", [], environment: scrubbed)
        let lines = Set(result.standardOutputText.split(separator: "\n").map(String.init))
        #expect(lines == ["PATH=/usr/bin:/bin", "HOME=/Users/x", "LANG=C", "DEVELOPER_DIR=/Xcode-beta.app"])
    }

    @Test func `only an absolute executable is run`() async {
        await #expect(throws: BoundedProcess.Failure.notAbsolute("sh")) {
            try await BoundedProcess.run("sh", ["-c", "true"], environment: environment)
        }
    }

    @Test func `cancelling the task terminates the child`() async {
        let environment = self.environment
        let task = Task {
            try await BoundedProcess.run("/bin/sleep", ["30"], environment: environment, timeout: .seconds(60))
        }
        try? await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        task.cancel()
        let outcome = await task.result
        // Half the child's 30 s sleep: the cancellation ended it, with room for a busy runner.
        #expect(ContinuousClock.now - start < .seconds(15))
        guard case .failure(let error) = outcome else {
            Issue.record("the child ran to completion")
            return
        }
        #expect(error as? BoundedProcess.Failure == .cancelled(executable: "/bin/sleep"))
    }
}
