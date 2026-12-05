import ReportSupport
import SourceCorpus
import Testing

private struct SampleFinding: PathPresentableFinding, Equatable {
    var path: String
    var fingerprintPath: String?
    var related: [RelatedLocation]

    func relativized(using presenter: PathPresenter) -> Self {
        Self(
            path: presenter.path(path),
            fingerprintPath: presenter.updatedFingerprintPath(from: path, preserving: fingerprintPath),
            related: related.map { RelatedLocation(path: presenter.path($0.path), line: $0.line, column: $0.column) }
        )
    }

    func fingerprintAnchored(to root: String) -> Self {
        Self(path: path, fingerprintPath: RepositoryRoot.relativize(path, to: root), related: related)
    }
}

private struct SampleSuppressed: SuppressedFindingContainer, Equatable {
    var finding: SampleFinding
    var reason: String?
}

private struct SampleDegraded: PathPresentableDegradedFile, Equatable {
    var path: String
    var detail: String
    func relativized(using presenter: PathPresenter) -> Self {
        Self(path: presenter.path(path), detail: presenter.text(detail))
    }
}

private struct SampleReport: PathPresentableReport, Equatable {
    var findings: [SampleFinding]
    var outOfScope: [SampleFinding]
    var suppressed: [SampleSuppressed]
    var degradedFiles: [SampleDegraded]
}

@Suite
struct PathPresentationProtocolTests {
    @Test func `PathPresentableReport relativizes and anchors findings, suppressed, and degraded files`() {
        let report = SampleReport(
            findings: [
                SampleFinding(
                    path: "/repo/Sources/A.swift",
                    fingerprintPath: nil,
                    related: [RelatedLocation(path: "/repo/Sources/B.swift", line: 3, column: 1)]
                )
            ],
            outOfScope: [],
            suppressed: [
                SampleSuppressed(
                    finding: SampleFinding(path: "/other/C.swift", fingerprintPath: "kept", related: []),
                    reason: "ok"
                )
            ],
            degradedFiles: [SampleDegraded(path: "/repo/Sources/Bad.swift", detail: "bad /repo/Sources/Bad.swift")]
        )
        let anchored = report.fingerprintsAnchored(to: "/repo")
        #expect(anchored.findings[0].fingerprintPath == "Sources/A.swift")

        let rel = report.relativized(to: "/repo")
        #expect(rel.findings[0].path == "Sources/A.swift")
        #expect(rel.findings[0].related[0].path == "Sources/B.swift")
        #expect(rel.findings[0].fingerprintPath == "Sources/A.swift")
        #expect(rel.suppressed[0].finding.path == "/other/C.swift")
        #expect(rel.suppressed[0].finding.fingerprintPath == "kept")
        #expect(rel.degradedFiles[0].path == "Sources/Bad.swift")
        #expect(rel.degradedFiles[0].detail == "bad Sources/Bad.swift")
    }
}
