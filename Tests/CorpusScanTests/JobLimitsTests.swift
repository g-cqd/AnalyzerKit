import Foundation
import Testing

@testable import CorpusScan

struct JobLimitsTests {
    @Test func `a scan over the file limit is refused; zero turns a limit off`() throws {
        try JobLimits.admit(files: 10, limit: 10)
        #expect(throws: JobLimits.Exceeded.self) { try JobLimits.admit(files: 11, limit: 10) }
        try JobLimits.admit(files: 1_000_000, limit: 0)
    }

    @Test func `bytes past the limit stop the run, and the message names the variable`() throws {
        try JobLimits.check(total: 4096, limit: 4096)
        do {
            try JobLimits.check(total: 4097, limit: 4096)
            Issue.record("no error")
        } catch {
            #expect(error.description.contains("ANALYZER_MAX_BYTES") && error.limit == 4096)
        }
        try JobLimits.check(total: .max, limit: 0)
    }

    @Test func `limits read from the environment: a non-negative integer, else the default`() {
        let name = "ANALYZER_MAX_FILES"
        #expect(JobLimits.limit(name, 7, environment: [:]) == 7)
        #expect(JobLimits.limit(name, 7, environment: [name: "12"]) == 12)
        #expect(JobLimits.limit(name, 7, environment: [name: "0"]) == 0)
        #expect(JobLimits.limit(name, 7, environment: [name: "-1"]) == 7)
        #expect(JobLimits.limit(name, 7, environment: [name: "lots"]) == 7)
        #expect(JobLimits.defaultMaxFiles == 250_000 && JobLimits.exitStatus == 75)
    }

    @Test func `cache files are trusted only when ours and writable by no one else`() {
        #expect(FactsStore.isTrusted(owner: 501, mode: 0o100644, account: 501))
        #expect(FactsStore.isTrusted(owner: 501, mode: 0o040700, account: 501))
        #expect(!FactsStore.isTrusted(owner: 502, mode: 0o100644, account: 501))
        #expect(!FactsStore.isTrusted(owner: 501, mode: 0o100664, account: 501))
        #expect(!FactsStore.isTrusted(owner: 501, mode: 0o040777, account: 501))
    }
}
