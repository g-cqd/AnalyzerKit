/// Shared typed failure surface for analyzer core libraries.
public enum AnalyzerError: Error, Sendable, Equatable, CustomStringConvertible, AnalyzerFileError {
    case fileUnreadable(path: String, underlying: String)
    case configurationUnreadable(path: String, underlying: String)
    case configurationInvalid(path: String, detail: String)
    case noInputs

    public var description: String {
        switch self {
        case .fileUnreadable(let path, let underlying):
            "cannot read \(path): \(underlying)"
        case .configurationUnreadable(let path, let underlying):
            "cannot read configuration \(path): \(underlying)"
        case .configurationInvalid(let path, let detail):
            "invalid configuration \(path): \(detail)"
        case .noInputs:
            "no Swift files to analyze"
        }
    }

    public static func fileReadFailed(path: String, detail: String) -> Self {
        .configurationUnreadable(path: path, underlying: detail)
    }

    public static func fileWriteFailed(path: String, detail: String) -> Self {
        .fileUnreadable(path: path, underlying: detail)
    }
}
