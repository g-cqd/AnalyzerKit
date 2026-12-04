import Foundation
import SourceCorpus
import Testing

struct SourcePathEscapeTests {
    @Test func `a path inside the root that links outside escapes; real files and outside spellings do not`() throws {
        try Scratch.with { scratch in
            let repo = scratch.path("repo")
            _ = try scratch.write("repo/Sources/A.swift")
            _ = try scratch.write("outside/Secret.swift")
            try scratch.link("repo/Sources/Leak.swift", to: scratch.path("outside/Secret.swift"))
            try scratch.link("repo/Sources/Alias.swift", to: scratch.path("repo/Sources/A.swift"))
            try scratch.link("repo/Out", to: scratch.path("outside"))
            #expect(!SourcePath.escapes(repo + "/Sources/A.swift", root: repo))
            #expect(!SourcePath.escapes("Sources/A.swift", root: repo))
            #expect(SourcePath.escapes(repo + "/Sources/Leak.swift", root: repo))
            #expect(SourcePath.escapes("Sources/Leak.swift", root: repo))
            #expect(SourcePath.escapes(repo + "/Out/Secret.swift", root: repo))
            #expect(!SourcePath.escapes(repo + "/Sources/Alias.swift", root: repo))
            // Spelled outside the root: the caller named it, so it is not an escape.
            #expect(!SourcePath.escapes(scratch.path("outside/Secret.swift"), root: repo))
            #expect(!SourcePath.escapes(repo + "/../outside/Secret.swift", root: repo))
        }
    }
}
