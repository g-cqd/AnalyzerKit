internal import SourceCorpus

#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

extension ToolchainResolution {
    /// The Linux order (ADR-0035): the toolchain `SWIFTLY_TOOLCHAIN` names, swiftly's in-use toolchain, the other
    /// installed swiftly toolchains newest first, then `systemLibrary`. Every candidate passes ``BinaryTrustChecker``;
    /// no `PATH` lookup and no process is involved.
    static func resolveLinux(
        environment: [String: String],
        home: String,
        systemLibrary: String = "/usr/lib/libIndexStore.so"
    ) -> Outcome {
        var trail = CandidateTrail()
        let dataHome = nonEmpty(environment["XDG_DATA_HOME"]) ?? home + "/.local/share"
        let swiftlyHome = nonEmpty(environment["SWIFTLY_HOME_DIR"]) ?? dataHome + "/swiftly"
        let toolchains = nonEmpty(environment["SWIFTLY_TOOLCHAINS_DIR"]) ?? swiftlyHome + "/toolchains"
        func toolchain(_ name: String, source: String) -> String? {
            guard isToolchainName(name) else {
                trail.note("libIndexStore: rejected \(source) \(name): not a toolchain name")
                return nil
            }
            return trail.attempt(toolchains + "/" + name + "/usr/lib/libIndexStore.so", source: source)
        }
        if let named = nonEmpty(environment["SWIFTLY_TOOLCHAIN"]),
            let library = toolchain(named, source: "SWIFTLY_TOOLCHAIN")
        {
            return trail.success(library)
        }
        if let inUse = swiftlyInUse(configuration: swiftlyHome + "/config.json") {
            if let library = toolchain(inUse, source: "swiftly in use") { return trail.success(library) }
        } else {
            trail.note("libIndexStore: no swiftly toolchain in use at \(swiftlyHome)")
        }
        let installed = (try? FileManager.default.contentsOfDirectory(atPath: toolchains)) ?? []
        for name in installed.filter(isToolchainName).sorted(by: isNewer) {
            if let library = toolchain(name, source: "swiftly toolchain") { return trail.success(library) }
        }
        if let library = trail.attempt(systemLibrary, source: "system") { return trail.success(library) }
        return trail.failure()
    }

    /// The `inUse` name of a swiftly `config.json`, read through ``BoundedFileReader``; nil when absent or unreadable.
    static func swiftlyInUse(configuration path: String) -> String? {
        struct Configuration: Decodable { let inUse: String? }
        guard let bytes = try? BoundedFileReader.read(path: path, cap: 64 << 10),
            let configuration = try? JSONDecoder().decode(Configuration.self, from: Data(bytes))
        else { return nil }
        return nonEmpty(configuration.inUse)
    }

    /// One directory name below the toolchains directory: no separator, no `.` or `..`, no NUL.
    static func isToolchainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    /// Whether toolchain `lhs` is newer than `rhs`, comparing dot- and dash-separated parts numerically where both are
    /// numbers, so `6.10.0` is newer than `6.9.0`.
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        let left = lhs.split { $0 == "." || $0 == "-" }
        let right = rhs.split { $0 == "." || $0 == "-" }
        for (part, other) in zip(left, right) where part != other {
            if let number = Int(part), let otherNumber = Int(other) { return number > otherNumber }
            return part > other
        }
        return left.count == right.count ? lhs > rhs : left.count > right.count
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// The candidates one resolution tried, in order, and why each lost: shared by the macOS and Linux orders.
struct CandidateTrail {
    private(set) var diagnostics: [String] = []
    private var attempted: Set<String> = []

    /// `path` when it passes ``BinaryTrustChecker``; each path is tried once.
    mutating func attempt(_ path: String, source: String) -> String? {
        guard attempted.insert(path).inserted else { return nil }
        let assessment = BinaryTrustChecker.assess(path)
        if let reason = assessment.rejection {
            diagnostics.append("libIndexStore: rejected \(source) \(assessment.path): \(reason)")
            return nil
        }
        diagnostics.append("libIndexStore: selected \(source) \(assessment.path)")
        return assessment.path
    }

    mutating func note(_ diagnostic: String) { diagnostics.append(diagnostic) }

    /// The outcome for `library`, with the toolchain's `sourcekit-lsp` beside it.
    func success(_ library: String) -> ToolchainResolution.Outcome {
        let server = ToolchainResolution.sourceKitLSP(besideLibrary: library)
        return ToolchainResolution.Outcome(
            libraryPath: library,
            diagnostics: diagnostics + [server.diagnostic],
            sourceKitLSPPath: server.path
        )
    }

    func failure() -> ToolchainResolution.Outcome {
        ToolchainResolution.Outcome(
            libraryPath: nil,
            diagnostics: diagnostics + ["libIndexStore: no trusted library found"]
        )
    }
}
