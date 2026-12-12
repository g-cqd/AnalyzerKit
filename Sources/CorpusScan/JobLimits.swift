internal import Dispatch
internal import Synchronization

#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#endif
#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

/// What one run of an analyzer may consume, whatever the corpus holds: a hostile or merely huge checkout cannot exhaust
/// the runner (a security review of fcheck 0.7.3 found per-file caps but no whole-job limit).
///
/// Three limits, each set by an environment variable (never by the project's configuration, which a pull request
/// controls), `0` turning it off:
/// - `ANALYZER_MAX_FILES` (250 000): files one scan may read; more fails the scan before any is read.
/// - `ANALYZER_MAX_BYTES` (4 GiB): source bytes the process may read across all its scans.
/// - `ANALYZER_TIME_LIMIT` (3600 seconds): the process's wall time from its first scan; past it the process writes
///   why to standard error and exits with ``exitStatus``, children included in its process group's fate.
///
/// A limit reached is never a partial success: the scan throws ``Exceeded`` (exit 75 in the tools), or the process
/// exits 75.
public enum JobLimits {
    /// The exit status of a run stopped by a limit (`EX_TEMPFAIL`).
    public static let exitStatus: Int32 = 75

    /// Checks whether `used` is within `limit` (with `limit == 0` meaning unlimited).
    ///
    /// @fc:proof realizes smt2:isWithinJobLimit
    /// @fc:spec requires: used >= 0
    /// @fc:spec requires: limit >= 0
    /// @fc:spec ensures: implies(limit == 0, result)
    /// @fc:spec ensures: implies(limit > 0 && used > limit, !result)
    public static func isWithinJobLimit(used: Int, limit: Int) -> Bool {
        limit == 0 || used <= limit
    }

    /// Computes remaining job quota without underflow.
    ///
    /// @fc:proof realizes smt2:remainingJobQuota
    /// @fc:spec requires: used >= 0
    /// @fc:spec requires: limit >= 0
    /// @fc:spec ensures: result >= 0
    /// @fc:spec ensures: result <= limit
    /// @fc:spec ensures: implies(used <= limit, used + result == limit)
    public static func remainingJobQuota(used: Int, limit: Int) -> Int {
        used <= limit ? limit - used : 0
    }

    /// A limit the run reached.
    public struct Exceeded: Error, Sendable, Equatable, CustomStringConvertible {
        public let what: String
        public let limit: Int
        public let variable: String

        public var description: String {
            "the run reached its limit of \(limit) \(what) (\(variable)); raise it or narrow the paths analyzed"
        }
    }

    public static let defaultMaxFiles = 250_000
    public static let defaultMaxBytes = 4 << 30
    public static let defaultTimeLimitSeconds = 3600

    /// Files one scan may read.
    public static var maxFiles: Int { limit("ANALYZER_MAX_FILES", defaultMaxFiles) }
    /// Source bytes the process may read.
    public static var maxBytes: Int { limit("ANALYZER_MAX_BYTES", defaultMaxBytes) }
    /// Seconds from the first scan to the forced exit.
    public static var timeLimitSeconds: Int { limit("ANALYZER_TIME_LIMIT", defaultTimeLimitSeconds) }

    private static let bytesRead = Atomic<Int>(0)
    private static let watchdogStarted = Atomic<Bool>(false)

    /// Throws when a scan of `count` files would pass ``maxFiles``.
    static func admit(files count: Int, limit: Int = maxFiles) throws(Exceeded) {
        guard limit == 0 || count <= limit else {
            throw Exceeded(what: "files (\(count) found)", limit: limit, variable: "ANALYZER_MAX_FILES")
        }
    }

    /// Counts `count` bytes read; throws once the process's total passes ``maxBytes``.
    static func charge(bytes count: Int) throws(Exceeded) {
        try check(total: bytesRead.add(count, ordering: .relaxed).newValue, limit: maxBytes)
    }

    /// Throws when `total` bytes pass `limit` (0: none).
    static func check(total: Int, limit: Int) throws(Exceeded) {
        guard limit == 0 || total <= limit else {
            throw Exceeded(what: "source bytes", limit: limit, variable: "ANALYZER_MAX_BYTES")
        }
    }

    /// Starts the process's deadline once, at its first scan.
    static func startDeadline() {
        let seconds = timeLimitSeconds
        guard seconds > 0, watchdogStarted.compareExchange(expected: false, desired: true, ordering: .relaxed).exchanged
        else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(seconds)) {
            let message = "the run reached its time limit of \(seconds) seconds (ANALYZER_TIME_LIMIT); stopped\n"
            _ = message.utf8CString.withUnsafeBufferPointer { buffer in
                unsafe write(STDERR_FILENO, buffer.baseAddress, buffer.count - 1)
            }
            _exit(exitStatus)
        }
    }

    /// A non-negative integer from `variable`, else `fallback`.
    static func limit(
        _ variable: String,
        _ fallback: Int,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int {
        guard let text = environment[variable], let value = Int(text), value >= 0 else {
            return fallback
        }
        return value
    }
}
