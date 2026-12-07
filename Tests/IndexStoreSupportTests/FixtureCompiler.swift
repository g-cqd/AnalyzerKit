#if canImport(IndexStoreDB)
    import Foundation
    import IndexStoreSupport

    /// The `swiftc` fixture stores are compiled with, and the arguments that select its platform: on macOS the one
    /// `xcrun` finds with the SDK it shows; on Linux the one beside the resolved `libIndexStore` (`<toolchain>/usr/bin`),
    /// which needs no SDK. Nil when the machine has none.
    struct FixtureCompiler: Sendable {
        let swiftc: String
        /// `-sdk <path>` on macOS, nothing on Linux.
        let platformArguments: [String]

        /// Whether fixture stores can be built and read here: a trusted `libIndexStore` and a compiler.
        static func canIndex() async -> Bool {
            guard await ToolchainResolution.resolve().libraryPath != nil else { return false }
            return await find() != nil
        }

        static func find() async -> FixtureCompiler? {
            #if os(Linux)
                guard let library = await ToolchainResolution.resolve().libraryPath else { return nil }
                let usr = URL(fileURLWithPath: library).deletingLastPathComponent().deletingLastPathComponent()
                let swiftc = usr.appending(path: "bin/swiftc").path
                guard FileManager.default.isExecutableFile(atPath: swiftc) else { return nil }
                return FixtureCompiler(swiftc: swiftc, platformArguments: [])
            #else
                guard let swiftc = firstLine("/usr/bin/xcrun", ["--find", "swiftc"]),
                    let sdk = firstLine("/usr/bin/xcrun", ["--show-sdk-path"])
                else { return nil }
                return FixtureCompiler(swiftc: swiftc, platformArguments: ["-sdk", sdk])
            #endif
        }

        /// `executable`'s first line of output, or nil when it fails.
        static func firstLine(_ executable: String, _ arguments: [String], in directory: String? = nil) -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do { try process.run() } catch { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        }
    }
#endif
