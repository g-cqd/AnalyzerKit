internal import AemiRuntime

/// Detached large-stack thread runner forwarding to `AemiRuntime.LargeStack` so callers importing only
/// `SourceCorpus` work under `MemberImportVisibility`.
public enum LargeStack {
    /// Default stack size (256 MiB, reserved lazily on demand).
    public static let defaultSize = AemiRuntime.LargeStack.defaultSize

    /// Runs `body` on a fresh detached thread whose stack is at least `stackSize` bytes, returning its result.
    public static func run<R: Sendable>(
        stackSize: Int = defaultSize,
        _ body: @escaping @Sendable () -> R
    ) async -> R {
        await AemiRuntime.LargeStack.run(stackSize: stackSize, body)
    }
}
