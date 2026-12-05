internal import AemiIO

#if canImport(FoundationEssentials)
    public import FoundationEssentials
#else
    public import Foundation
#endif

/// Writes diagnostics to `stderr` without linking corelibs Foundation's `FileHandle` (~51 MiB ICU on Linux).
public struct StandardErrorWriter: Sendable {
    public static let standard = StandardErrorWriter()

    public init() {}

    public func write(_ bytes: Data) {
        try? DescriptorWriter.standardError.write(bytes)
    }

    public func write(_ string: String) {
        try? DescriptorWriter.standardError.write(Array(string.utf8))
    }
}
