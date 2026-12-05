import AemiProcess
import Foundation
import Synchronization
import Testing

@testable import ProcessSupport

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// What a run leaves behind and how it is supervised (ADR-0030): a child's descendants that left its group, a process
/// holding its token, the signal that ended it, a monitor, sampled usage and a memory limit.
@Suite struct BoundedProcessSupervisionTests {
    private let environment = BoundedProcess.scrubbedEnvironment(source: ProcessInfo.processInfo.environment)
    private static let perl = "/usr/bin/perl"

    /// Whether `pid` stopped executing; a container without a reaping init can keep its zombie forever.
    private func gone(_ pid: Int32) async throws -> Bool {
        for _ in 0..<100 {
            if BoundedProcess.hasTerminated(pid) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func marker() -> String {
        FileManager.default.temporaryDirectory.appending(path: "bounded-\(UUID().uuidString)").path
    }

    private func pid(in path: String) throws -> Int32 {
        try #require(
            Int32(String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: perl)))
    func `a descendant that left the group is terminated once the child has exited`() async throws {
        let path = marker()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let result = try await BoundedProcess.run(
            Self.perl,
            [
                "-e",
                "if (fork() == 0) { setpgrp(0,0); open(F, '>', '\(path)'); print F $$; close F; sleep 60; exit 0 } sleep 1; exit 0",
            ],
            environment: environment
        )
        #expect(result.exitStatus == 0)
        let escaped = try pid(in: path)
        #expect(result.reaped.contains(escaped))
        #expect(try await gone(escaped))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: perl)))
    func `a descendant that left the group is terminated when the child times out`() async throws {
        let path = marker()
        defer { try? FileManager.default.removeItem(atPath: path) }
        await #expect(throws: BoundedProcess.Failure.self) {
            try await BoundedProcess.run(
                Self.perl,
                [
                    "-e",
                    "if (fork() == 0) { setpgrp(0,0); open(F, '>', '\(path)'); print F $$; close F; sleep 60; exit 0 } sleep 60",
                ],
                environment: environment,
                timeout: .milliseconds(800)
            )
        }
        #expect(try await gone(try pid(in: path)))
    }

    @Test func `nothing is reaped when the session is left alone`() async throws {
        var options = BoundedProcess.Options()
        options.reapsSession = false
        let result = try await BoundedProcess.run(
            "/bin/sh",
            ["-c", "exit 0"],
            environment: environment,
            options: options
        )
        #expect(result.reaped.isEmpty)
        #expect(result.processIdentifier > 1)
    }

    /// A process outside the child's session (it called `setsid`) that holds the token. Apple platform binaries hide
    /// their environment, so on macOS the holder must be another executable: Xcode's Python.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: tokenHolder)))
    func `a process that left the session is found by the token it carries`() async throws {
        let path = marker()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var options = BoundedProcess.Options()
        options.environmentToken = "ANALYZERKIT_TEST_TOKEN=\(UUID().uuidString)"
        let script = """
            import os, time
            if os.fork() == 0:
                os.setsid()
                with open('\(path)', 'w') as f: f.write(str(os.getpid()))
                time.sleep(60)
            time.sleep(0.5)
            """
        let result = try await BoundedProcess.run(
            Self.tokenHolder,
            ["-c", script],
            environment: environment,
            options: options
        )
        let holder = try pid(in: path)
        #expect(result.reaped.contains(holder))
        #expect(try await gone(holder))
    }

    private static var tokenHolder: String {
        #if os(macOS)
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"
        #else
            "/usr/bin/python3"
        #endif
    }

    @Test func `the signal that ended the child is reported`() async throws {
        let result = try await BoundedProcess.run("/bin/sh", ["-c", "kill -SEGV $$"], environment: environment)
        #expect(result.terminationSignal == SIGSEGV)
        #expect(result.exitStatus == 128 + SIGSEGV)
        let exited = try await BoundedProcess.run("/bin/sh", ["-c", "exit 139"], environment: environment)
        #expect(exited.terminationSignal == nil)
        #expect(exited.exitStatus == 139)
    }

    @Test func `a monitor stops the child and the reason is kept`() async throws {
        let start = ContinuousClock.now
        let result = try await BoundedProcess.run(
            "/bin/sleep",
            ["30"],
            environment: environment,
            timeout: .seconds(20)
        ) { control in
            #expect(control.processIdentifier > 1)
            try? await Task.sleep(for: .milliseconds(200))
            control.stop(reason: "seen enough")
            control.stop(reason: "a second reason is ignored")
        }
        #expect(result.stopReason == "seen enough")
        #expect(result.terminationSignal == SIGTERM)
        // Half the 30 s sleep and well inside the 20 s timeout: stopped by the monitor, with room for a busy runner.
        #expect(ContinuousClock.now - start < .seconds(15))
    }

    @Test func `a monitor that never stops the child does not change the run`() async throws {
        let result = try await BoundedProcess.run("/bin/sh", ["-c", "echo done"], environment: environment) { _ in
            try? await Task.sleep(for: .seconds(60))
        }
        #expect(result.stopReason == nil)
        #expect(result.standardOutputText == "done\n")
    }

    @Test func `the session's usage is sampled while the child runs`() async throws {
        var options = BoundedProcess.Options()
        options.sampling = .milliseconds(20)
        // The child spins until the monitor has seen it use the CPU, then for 25 sampling intervals more, so how long
        // it lives does not depend on how soon a busy runner schedules the sampler (a fixed amount of work could end
        // before the sampler's second wake-up, leaving one sample of nothing).
        let result = try await BoundedProcess.run(
            "/bin/sh",
            ["-c", "while :; do :; done"],
            environment: environment,
            options: options
        ) { control in
            while !Task.isCancelled, (ProcessTable.usage(of: control.processIdentifier)?.cpuNanoseconds ?? 0) == 0 {
                try? await Task.sleep(for: .milliseconds(10))
            }
            try? await Task.sleep(for: .milliseconds(500))
            control.stop(reason: "sampled")
        }
        #expect(result.stopReason == "sampled")
        let usage = try #require(result.usage)
        #expect(usage.samples > 1)
        #expect(usage.cpuNanoseconds > 0)
        #expect(usage.peakFootprintBytes > 0)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: perl)))
    func `a child past the memory limit is stopped`() async throws {
        var options = BoundedProcess.Options()
        options.memoryLimitBytes = 64 << 20
        options.sampling = .milliseconds(25)
        let result = try await BoundedProcess.run(
            Self.perl,
            ["-e", "my $x = 'a' x 400_000_000; sleep 30"],
            environment: environment,
            timeout: .seconds(20),
            options: options
        )
        #expect(result.stopReason?.hasPrefix("memory limit") == true)
        #expect((result.usage?.peakFootprintBytes ?? 0) > 64 << 20)
    }

    @Test func `the continuous clock is a deadline too`() async {
        var options = BoundedProcess.Options()
        options.deadlineClock = .continuous
        await #expect(throws: BoundedProcess.Failure.timedOut(executable: "/bin/sleep", after: .milliseconds(300))) {
            try await BoundedProcess.run(
                "/bin/sleep",
                ["30"],
                environment: environment,
                timeout: .milliseconds(300),
                options: options
            )
        }
    }

    /// Only the three standard descriptors reach the child, even one this process opened without close-on-exec.
    @Test func `no descriptor of this process reaches the child`() async throws {
        let path = marker()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let descriptor = unsafe open(path, O_CREAT | O_RDWR, 0o600)
        try #require(descriptor > 2)
        defer { close(descriptor) }
        let sentinel = Array("inherited-fd-sentinel".utf8)
        _ = sentinel.withUnsafeBytes { buffer in
            unsafe write(descriptor, buffer.baseAddress, buffer.count)
        }
        _ = lseek(descriptor, 0, SEEK_SET)
        // Check the descriptor directly in the shell rather than listing `/dev/fd`: `ls /dev/fd` opens
        // its own directory descriptors at fd 3/4, colliding with a low-numbered parent descriptor.
        // Note: dash (Linux /bin/sh) treats a bad-fd redirection error on a utility as fatal for the
        // shell line, skipping `|| echo CLOSED`, so test with `exec` in a subshell instead.
        let probe = "if (exec <&\(descriptor)) 2>/dev/null; then echo LEAKED; else echo CLOSED; fi"
        let result = try await BoundedProcess.run("/bin/sh", ["-c", probe], environment: environment)
        #expect(result.standardOutputText.trimmingCharacters(in: .whitespacesAndNewlines) == "CLOSED")
    }

    @Test func `every piece of output reaches the observer`() async throws {
        let seen = Mutex<[UInt8]>([])
        var options = BoundedProcess.Options()
        options.outputObserver = { chunk in
            if chunk.stream == .standardOutput { seen.withLock { $0 += chunk.bytes } }
        }
        let result = try await BoundedProcess.run(
            "/bin/sh",
            ["-c", "echo one; sleep 0.1; echo two"],
            environment: environment,
            options: options
        )
        #expect(seen.withLock { $0 } == result.standardOutput)
    }

    @Test func `the toolchain policy keeps what selects a toolchain`() {
        let source = [
            "PATH": "/bin", "DEVELOPER_DIR": "/X", "SDKROOT": "/S", "TOOLCHAINS": "t",
            "SWIFTLY_HOME_DIR": "/sh", "SWIFTLY_BIN_DIR": "/sb", "SECRET": "s",
        ]
        #expect(
            BoundedProcess.environment(.toolchain, source: source) == [
                "PATH": "/bin", "DEVELOPER_DIR": "/X", "SDKROOT": "/S", "TOOLCHAINS": "t",
                "SWIFTLY_HOME_DIR": "/sh", "SWIFTLY_BIN_DIR": "/sb",
            ]
        )
        #expect(
            BoundedProcess.environment(.scrubbed, overrides: ["A": "1"], source: source) == ["PATH": "/bin", "A": "1"]
        )
        #expect(
            BoundedProcess.environment(.scrubbedAdding(["SECRET"]), source: source) == ["PATH": "/bin", "SECRET": "s"]
        )
    }

    @Test func `a child runs at a lower priority when asked`() async throws {
        for priority in [BoundedProcess.Priority.utility, .background] {
            var options = BoundedProcess.Options()
            options.priority = priority
            let result = try await BoundedProcess.run(
                "/bin/sh",
                ["-c", "echo ok"],
                environment: environment,
                options: options
            )
            #expect(result.standardOutputText == "ok\n")
        }
    }
}

extension BoundedProcessSupervisionTests {
    @Test func `the termination check distinguishes a live process from a missing one`() {
        #expect(!BoundedProcess.hasTerminated(getpid()))
        #expect(BoundedProcess.hasTerminated(Int32.max))
    }
}
