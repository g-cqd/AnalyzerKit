internal import AemiJSON
internal import AemiKernel
internal import SourceCorpus

#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

/// Persists corpus-level analysis results (e.g. `CheckThenAct` or `SelfStoreCycleRule` findings) keyed by
/// `(build identity, pass name, sorted per-file fingerprints, configuration salt)`.
///
/// On a warm run where no corpus file or configuration changed, the entire `Program` + `Summaries` pass is served
/// directly from disk in milliseconds instead of re-reading and re-parsing every Swift file. Any single file edit
/// invalidates the corpus key and recomputes cleanly (so cross-file summaries never go stale).
public enum CorpusResultCache {
    /// Computes a deterministic hex key covering `identity`, `pass`, `salt`, and every `(path, fingerprint)` pair.
    public static func key(
        identity: CacheIdentity,
        pass: String,
        salt: String,
        fileFingerprints: [(path: String, fingerprint: String)]
    ) -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(128 + fileFingerprints.count * 64)
        func append(_ string: String) {
            buffer.append(contentsOf: string.utf8)
            buffer.append(0x1F)
        }
        append(identity.tool)
        append(identity.version)
        append(identity.build)
        append(pass)
        append(salt)
        for entry in fileFingerprints.sorted(by: { $0.path < $1.path }) {
            append(entry.path)
            append(entry.fingerprint)
        }
        return String(XXH64.hash(buffer, seed: 0xC049_05CA_CE1E_0001), radix: 16) + "-" + String(buffer.count)
    }

    /// Loads a previously stored value for `(location, pass, key)`, or returns `nil` on a miss or decode error.
    public static func load<T: Codable>(
        _ type: T.Type,
        from location: CacheLocation,
        pass: String,
        key: String
    ) -> T? {
        let path = filePath(location: location, pass: pass)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let entry = try? AemiJSON.JSONDecoder().decode(Envelope<T>.self, from: [UInt8](data)),
            entry.key == key
        else { return nil }
        return entry.value
    }

    /// Persists `value` for `(location, pass, key)` atomically; failures are ignored so caching never breaks a run.
    public static func save<T: Codable>(
        _ value: T,
        to location: CacheLocation,
        pass: String,
        key: String
    ) {
        let path = filePath(location: location, pass: pass)
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try AemiJSON.JSONEncoder().encode(Envelope(key: key, value: value))
            try data.write(to: url, options: .atomic)
        } catch {
            // Cache writes are best-effort.
        }
    }

    private struct Envelope<T: Codable>: Codable {
        let key: String
        let value: T
    }

    private static func filePath(location: CacheLocation, pass: String) -> String {
        let wsHash = String(XXH64.hash(Array(location.workspace.utf8)), radix: 16)
        let safePass = pass.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        return location.root + "/corpus-results/" + wsHash + "-" + String(safePass) + ".json"
    }
}
