import Foundation
import Testing

@testable import IndexStoreSupport

/// The Linux resolution order (ADR-0035): the toolchain `SWIFTLY_TOOLCHAIN` names, swiftly's in-use toolchain, the
/// other installed swiftly toolchains newest first, then the system library. Pure filesystem: it runs on every host.
@Suite struct LinuxToolchainResolutionTests {
    private struct Fixture {
        let root: String
        var home: String { root + "/home" }
        var swiftly: String { home + "/.local/share/swiftly" }

        @discardableResult
        func file(_ path: String, mode: Int = 0o644, contents: String = "") throws -> String {
            let url = URL(fileURLWithPath: path.hasPrefix("/") ? path : root + "/" + path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(contents.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: url.deletingLastPathComponent().path
            )
            return url.path
        }

        @discardableResult
        func toolchain(_ name: String, in directory: String? = nil) throws -> String {
            try file((directory ?? swiftly + "/toolchains") + "/" + name + "/usr/lib/libIndexStore.so")
        }

        func inUse(_ name: String, home: String? = nil) throws {
            try file((home ?? swiftly) + "/config.json", contents: #"{"inUse": "\#(name)", "version": "1.2.0"}"#)
        }

        func resolve(_ environment: [String: String] = [:], system: String? = nil) -> ToolchainResolution.Outcome {
            ToolchainResolution.resolveLinux(
                environment: environment,
                home: home,
                systemLibrary: system ?? root + "/usr/lib/libIndexStore.so"
            )
        }
    }

    private func fixture(_ body: (Fixture) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "linux-toolchain-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(Fixture(root: url.path))
    }

    @Test func `swiftly's in-use toolchain wins over a newer installed one`() throws {
        try fixture { f in
            let used = try f.toolchain("6.4.3")
            try f.toolchain("6.5.0")
            try f.inUse("6.4.3")
            let outcome = f.resolve()
            #expect(outcome.libraryPath == used)
            #expect(outcome.diagnostics.contains { $0.contains("swiftly in use") && $0.contains(used) })
        }
    }

    @Test func `SWIFTLY_TOOLCHAIN names the toolchain ahead of the in-use one`() throws {
        try fixture { f in
            try f.toolchain("6.4.3")
            let named = try f.toolchain("6.5.0")
            try f.inUse("6.4.3")
            #expect(f.resolve(["SWIFTLY_TOOLCHAIN": "6.5.0"]).libraryPath == named)
        }
    }

    @Test func `SWIFTLY_HOME_DIR and SWIFTLY_TOOLCHAINS_DIR relocate swiftly as CI does`() throws {
        try fixture { f in
            let home = f.root + "/runner/swiftly/home"
            try f.inUse("6.4.3", home: home)
            let fromHome = try f.toolchain("6.4.3", in: home + "/toolchains")
            #expect(f.resolve(["SWIFTLY_HOME_DIR": home]).libraryPath == fromHome)
            let elsewhere = try f.toolchain("6.4.3", in: f.root + "/toolchains")
            let outcome = f.resolve(["SWIFTLY_HOME_DIR": home, "SWIFTLY_TOOLCHAINS_DIR": f.root + "/toolchains"])
            #expect(outcome.libraryPath == elsewhere)
        }
    }

    @Test func `an untrusted in-use library loses to the newest installed one, compared by version`() throws {
        try fixture { f in
            let rejected = try f.toolchain("6.4.3")
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: rejected)
            try f.toolchain("6.9.0")
            let newest = try f.toolchain("6.10.0")
            try f.inUse("6.4.3")
            let outcome = f.resolve()
            #expect(outcome.libraryPath == newest)
            #expect(outcome.diagnostics.contains { $0.contains(rejected) && $0.contains("writable") })
        }
    }

    @Test func `the system library is last, and nothing trusted fails with every rejection`() throws {
        try fixture { f in
            let system = try f.file("usr/lib/libIndexStore.so")
            #expect(f.resolve().libraryPath == system)
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: system)
            let failed = f.resolve()
            #expect(failed.libraryPath == nil)
            #expect(failed.diagnostics.contains { $0.contains(system) && $0.contains("writable") })
            #expect(failed.diagnostics.last == "libIndexStore: no trusted library found")
        }
    }

    @Test func `a toolchain name that leaves the toolchains directory is refused`() throws {
        try fixture { f in
            try f.file("outside/usr/lib/libIndexStore.so")
            try f.inUse("../../../../outside")
            let outcome = f.resolve(["SWIFTLY_TOOLCHAIN": "a/../../../../../outside"])
            #expect(outcome.libraryPath == nil)
            #expect(outcome.diagnostics.contains { $0.contains("not a toolchain name") })
        }
    }

    @Test func `the toolchain's sourcekit-lsp comes with its library`() throws {
        try fixture { f in
            try f.toolchain("6.4.3")
            let server = try f.file(f.swiftly + "/toolchains/6.4.3/usr/bin/sourcekit-lsp", mode: 0o755)
            try f.inUse("6.4.3")
            #expect(f.resolve().sourceKitLSPPath == server)
        }
    }
}
