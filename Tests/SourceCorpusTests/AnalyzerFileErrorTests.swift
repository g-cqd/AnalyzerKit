import Foundation
import SourceCorpus
import Testing

private enum SampleToolError: AnalyzerFileError, Equatable {
    case read(path: String, detail: String)
    case invalid(path: String, detail: String)
    case write(path: String, detail: String)

    static func fileReadFailed(path: String, detail: String) -> Self { .read(path: path, detail: detail) }
    static func configurationInvalid(path: String, detail: String) -> Self { .invalid(path: path, detail: detail) }
    static func fileWriteFailed(path: String, detail: String) -> Self { .write(path: path, detail: detail) }
}

@Suite
struct AnalyzerFileErrorTests {
    @Test func `BoundedFileReader maps unreadable and oversized files into AnalyzerFileError`() throws {
        let missing = "/nonexistent-\(UUID().uuidString).json"
        #expect(throws: SampleToolError.read(path: missing, detail: "not a regular file")) {
            _ = try BoundedFileReader.readConfiguration(path: missing, as: SampleToolError.self)
        }

        let tmp = FileManager.default.temporaryDirectory.appending(path: "bfr-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("{\"ok\":true}".utf8).write(to: tmp)
        let data = try BoundedFileReader.readConfiguration(path: tmp.path, cap: 64, as: SampleToolError.self)
        #expect(data == Data("{\"ok\":true}".utf8))

        #expect(throws: SampleToolError.invalid(path: tmp.path, detail: "exceeds 4 byte cap")) {
            _ = try BoundedFileReader.readConfiguration(path: tmp.path, cap: 4, as: SampleToolError.self)
        }
    }
}
