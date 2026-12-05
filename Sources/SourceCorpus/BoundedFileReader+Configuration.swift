#if canImport(FoundationEssentials)
    public import FoundationEssentials
#else
    public import Foundation
#endif

extension BoundedFileReader {
    /// Why a configuration-class file was not read, in the two kinds every analyzer reports.
    public enum ConfigurationFailure: Error, Equatable, Sendable {
        /// Not a regular file, or the system refused to open it; the text says which.
        case unreadable(String)
        /// Larger than the cap.
        case tooLarge(cap: Int)

        /// The detail an analyzer's `configurationInvalid` error carries for ``tooLarge(cap:)``.
        public var invalidDetail: String? {
            if case .tooLarge(let cap) = self { "exceeds \(cap) byte cap" } else { nil }
        }
    }

    /// Reads a small configuration-class file, stat first so a hostile or accidental giant JSON is rejected
    /// before it is read, and fails closed.
    ///
    /// The wording of an unreadable file is Foundation's, which the analyzers print: a missing path, a
    /// directory or a device reads as "not a regular file", and a regular file the system refuses reads as the
    /// error `Data(contentsOf:)` throws. ``read(path:cap:)`` is the faster read for source files, which have
    /// no such wording to keep.
    /// - Parameters:
    ///   - path: the file.
    ///   - cap: the largest size accepted, in bytes.
    /// - Throws: a ``ConfigurationFailure``.
    /// - Complexity: O(*n*) in the file size.
    public static func readConfiguration(path: String, cap: Int = configByteCap) throws(ConfigurationFailure) -> Data {
        // attributesOfItem, not URL resource values, which are corelibs-only; the caller canonicalizes paths, so
        // symlinks are already resolved here.
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard (attributes?[.type] as? FileAttributeType) == .typeRegular else {
            throw .unreadable("not a regular file")
        }
        if let size = attributes?[.size] as? Int, size > cap {
            throw .tooLarge(cap: cap)
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw .unreadable(String(describing: error))
        }
        guard data.count <= cap else { throw .tooLarge(cap: cap) }
        return data
    }
}

/// Error protocol implemented by analyzer tool error enums so bounded file reads and baseline persistence map failures
/// directly into the tool's typed error without per-tool wrapper files.
public protocol AnalyzerFileError: Error {
    static func fileReadFailed(path: String, detail: String) -> Self
    static func configurationInvalid(path: String, detail: String) -> Self
    static func fileWriteFailed(path: String, detail: String) -> Self
}

extension BoundedFileReader {
    /// Reads a configuration-class file and maps ``ConfigurationFailure`` directly into `E`.
    public static func readConfiguration<E: AnalyzerFileError>(
        path: String,
        cap: Int = configByteCap,
        as _: E.Type = E.self
    ) throws(E) -> Data {
        do {
            return try readConfiguration(path: path, cap: cap)
        } catch {
            switch error {
            case .unreadable(let detail):
                throw E.fileReadFailed(path: path, detail: detail)
            case .tooLarge:
                throw E.configurationInvalid(path: path, detail: error.invalidDetail ?? "exceeds \(cap) byte cap")
            }
        }
    }
}
