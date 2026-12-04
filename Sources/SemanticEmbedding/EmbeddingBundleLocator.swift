#if canImport(FoundationEssentials)
    public import FoundationEssentials
#else
    public import Foundation
#endif
#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#endif

/// Where a tool looks for a Core ML embedding bundle it was shipped with, so a distribution that includes a model uses
/// it with no flag. A plain binary and every dev or test build ship none, which leaves the on-device default in charge.
public enum EmbeddingBundleLocator {
    /// The environment variable that overrides the location, for installs that keep the binary apart from its
    /// resources: `<TOOL>_EMBEDDING_BUNDLE`, the tool's name upper-cased with `-` as `_`.
    public static func environmentVariable(tool: String) -> String {
        tool.uppercased().replacing("-", with: "_") + "_EMBEDDING_BUNDLE"
    }

    /// The bundle next to the running executable, or the one the environment names.
    ///
    /// The executable is `argv[0]` (as `Bundle.main` resolves a command-line tool from it), not `Bundle`: that lives in
    /// corelibs Foundation and would link ICU on Linux.
    public static func directory(tool: String) -> URL? {
        let executable = URL(fileURLWithPath: CommandLine.arguments.first ?? tool).resolvingSymlinksInPath()
        return directory(
            tool: tool,
            executableDirectory: executable.deletingLastPathComponent(),
            override: ProcessInfo.processInfo.environment[environmentVariable(tool: tool)]
        )
    }

    /// The search itself, without process globals. In order: `override`, `<executableDirectory>/Models/MiniLM`, then
    /// `<executableDirectory>/../share/<tool>/Models/MiniLM` (the FHS and Homebrew layout). The first that holds a
    /// `.mlpackage` or `.mlmodelc` wins; `nil` when none does. Each candidate is resolved through symlinks, because
    /// `contentsOfDirectory` does not traverse a URL that is itself a link to a directory.
    public static func directory(tool: String, executableDirectory: URL, override: String?) -> URL? {
        var candidates: [URL] = []
        if let override, !override.isEmpty { candidates.append(URL(fileURLWithPath: override)) }
        candidates.append(executableDirectory.appending(path: "Models/MiniLM"))
        candidates.append(
            executableDirectory.deletingLastPathComponent().appending(path: "share/\(tool)/Models/MiniLM")
        )
        return candidates.map { $0.resolvingSymlinksInPath() }.first {
            isTrustedBundleDirectory($0.path) && holdsModel($0)
        }
    }

    private static func holdsModel(_ directory: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return names.contains { $0.hasSuffix(".mlpackage") || $0.hasSuffix(".mlmodelc") }
    }

    /// Refuses group- or world-writable model directories or directories owned by another non-root user.
    private static func isTrustedBundleDirectory(_ path: String) -> Bool {
        var info = stat()
        guard unsafe lstat(path, &info) == 0,
            UInt32(info.st_mode) & UInt32(S_IFMT) == UInt32(S_IFDIR)
        else { return false }
        let owner = info.st_uid
        guard owner == 0 || owner == getuid() else { return false }
        #if os(Linux)
            // Linux user-private-group (umask 0002) directories are 0o775 owned by the user's own GID;
            // reject world-writable directories and group-writable directories owned by another group.
            if UInt32(info.st_mode) & 0o002 != 0 { return false }
            if UInt32(info.st_mode) & 0o020 != 0, info.st_gid != getgid() { return false }
            return true
        #else
            return UInt32(info.st_mode) & 0o022 == 0
        #endif
    }
}
