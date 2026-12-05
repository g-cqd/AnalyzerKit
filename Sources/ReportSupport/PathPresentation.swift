internal import SourceCorpus

/// Secondary file location attached to a finding (a cycle link in `arcleak`, a duplicate region in `dolly`).
public struct RelatedLocation: Sendable, Codable, Equatable, Hashable {
    public let path: String
    public let line: Int
    public let column: Int

    public init(path: String, line: Int, column: Int) {
        self.path = path
        self.line = line
        self.column = column
    }
}

/// Finding that supports path relativization (`--relative-to`) and repository-root fingerprint anchoring.
public protocol PathPresentableFinding: Sendable {
    func relativized(using presenter: PathPresenter) -> Self
    func fingerprintAnchored(to root: String) -> Self
}

/// Suppressed-finding wrapper whose inner finding can be transformed.
public protocol SuppressedFindingContainer: Sendable {
    associatedtype Finding
    var finding: Finding { get }
    var reason: String? { get }
    init(finding: Finding, reason: String?)
}

/// Degraded-file record whose path (and optional detail text) can be relativized.
public protocol PathPresentableDegradedFile: Sendable {
    func relativized(using presenter: PathPresenter) -> Self
}

/// Report whose findings, out-of-scope findings, suppressed findings, and degraded files can be relativized and
/// fingerprint-anchored using the shared ``PathPresenter`` / ``RepositoryRoot`` logic.
public protocol PathPresentableReport: Sendable {
    associatedtype Finding: PathPresentableFinding
    associatedtype Suppressed: SuppressedFindingContainer where Suppressed.Finding == Finding
    associatedtype Degraded: PathPresentableDegradedFile

    var findings: [Finding] { get set }
    var outOfScope: [Finding] { get set }
    var suppressed: [Suppressed] { get set }
    var degradedFiles: [Degraded] { get set }
}

extension PathPresentableReport {
    /// Rewrites every reported path to be relative to `root`, leaving paths outside `root` absolute.
    public func relativized(to root: String) -> Self {
        let presenter = PathPresenter(root: root)
        var copy = self
        copy.findings = findings.map { $0.relativized(using: presenter) }
        copy.outOfScope = outOfScope.map { $0.relativized(using: presenter) }
        copy.suppressed = suppressed.map {
            Suppressed(finding: $0.finding.relativized(using: presenter), reason: $0.reason)
        }
        copy.degradedFiles = degradedFiles.map { $0.relativized(using: presenter) }
        return copy
    }

    /// Anchors every finding's `fingerprintPath` relative to `root` so baselines and SARIF agree across checkouts.
    public func fingerprintsAnchored(to root: String) -> Self {
        var copy = self
        copy.findings = findings.map { $0.fingerprintAnchored(to: root) }
        copy.outOfScope = outOfScope.map { $0.fingerprintAnchored(to: root) }
        copy.suppressed = suppressed.map {
            Suppressed(finding: $0.finding.fingerprintAnchored(to: root), reason: $0.reason)
        }
        return copy
    }
}

extension PathPresenter {
    /// Returns the stripped path when stripping changed `sourcePath`, otherwise keeps `existingFingerprintPath`.
    public func updatedFingerprintPath(from sourcePath: String, preserving existingFingerprintPath: String?) -> String?
    {
        let stripped = path(sourcePath)
        return stripped != sourcePath ? stripped : existingFingerprintPath
    }
}
