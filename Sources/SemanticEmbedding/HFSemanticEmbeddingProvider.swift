#if canImport(CoreML)
    internal import AemiJSON
    import CoreML
    public import Foundation
    import WordPiece

    /// A provider backed by a Core ML model and a HuggingFace BERT WordPiece tokenizer (`WordPieceTokenizer`, built in
    /// rather than pulled from swift-transformers). The opt-in `--embedding-bundle`: a directory holding the Core ML
    /// model (`.mlpackage` or `.mlmodelc`, compiled on first use) and the tokenizer folder (`tokenizer.json`, …). It covers
    /// the standard feature-extraction shape of CodeBERT, GraphCodeBERT, jina-embeddings-v2-base-code, CodeT5+ and MiniLM.
    /// A code-trained bundle gives materially higher recall than the on-device default.
    public final class HFSemanticEmbeddingProvider: SemanticEmbeddingProvider, @unchecked Sendable {
        public let embeddingDimension: Int
        public let providerName: String

        /// - Parameters:
        ///   - bundleDir: directory holding both the Core ML bundle and the HF
        ///     tokenizer folder.
        ///   - modelURL: explicit model-bundle override; when `nil` the provider
        ///     picks the first `.mlpackage` / `.mlmodelc` in `bundleDir`.
        ///   - maxLength: cap on post-tokenization sequence length.
        ///   - inputIDsName / attentionMaskName / tokenTypeIDsName /
        ///     positionIDsName: model input feature names (optional inputs are
        ///     fed only when the model declares them).
        ///   - lastHiddenStateName: per-token output (mean-pooled here).
        public init(
            bundleDir: URL,
            modelURL: URL? = nil,
            maxLength: Int,
            inputIDsName: String = "input_ids",
            attentionMaskName: String = "attention_mask",
            tokenTypeIDsName: String? = "token_type_ids",
            positionIDsName: String? = "position_ids",
            lastHiddenStateName: String = "last_hidden_state"
        ) async throws {
            self.providerName = "bundle:\(bundleDir.lastPathComponent)"
            let resolvedModelURL: URL
            if let modelURL {
                resolvedModelURL = modelURL
            } else if let found = HFSemanticEmbeddingProvider.findModel(in: bundleDir) {
                resolvedModelURL = found
            } else {
                throw SemanticEmbeddingError.modelLoadFailed(
                    underlying: HFProviderError.noModel(bundleDir.path)
                )
            }

            let compiledURL = try await CoreMLModelLoader.compile(resolvedModelURL)

            self.model = try CoreMLModelLoader.loadRunnable(compiledURL: compiledURL) { candidate in
                HFSemanticEmbeddingProvider.probeSucceeds(
                    candidate,
                    inputIDsName: inputIDsName,
                    attentionMaskName: attentionMaskName,
                    tokenTypeIDsName: tokenTypeIDsName,
                    positionIDsName: positionIDsName
                )
            }

            do {
                self.tokenizer = try WordPieceTokenizer(bundleDir: bundleDir)
            } catch {
                throw SemanticEmbeddingError.modelLoadFailed(underlying: error)
            }

            self.maxLength = maxLength
            self.inputIDsName = inputIDsName
            self.attentionMaskName = attentionMaskName
            self.tokenTypeIDsName = tokenTypeIDsName
            self.positionIDsName = positionIDsName

            // Resolve output name: requested, then common alternates, then the
            // first declared multi-array output.
            let declaredOutputs = model.modelDescription.outputDescriptionsByName
            if declaredOutputs[lastHiddenStateName] != nil {
                self.lastHiddenStateName = lastHiddenStateName
            } else if declaredOutputs["hidden_states"] != nil {
                self.lastHiddenStateName = "hidden_states"
            } else if declaredOutputs["output"] != nil {
                self.lastHiddenStateName = "output"
            } else if let first = declaredOutputs.first(where: { $0.value.type == .multiArray }) {
                self.lastHiddenStateName = first.key
            } else {
                self.lastHiddenStateName = lastHiddenStateName
            }

            // Which optional inputs does the model actually accept?
            let inputDescriptions = model.modelDescription.inputDescriptionsByName
            let declaredInputs = Set(inputDescriptions.keys)
            self.acceptsTokenTypeIDs = tokenTypeIDsName.map(declaredInputs.contains) ?? false
            self.acceptsPositionIDs = positionIDsName.map(declaredInputs.contains) ?? false

            // Fixed input shape? Fully-baked exports declare `input_ids` as e.g.
            // [1, 128]; dynamic exports use [1, 1] or unconstrained.
            if let inputDesc = inputDescriptions[inputIDsName],
                let shape = inputDesc.multiArrayConstraint?.shape,
                shape.count == 2, shape[1].intValue > 1
            {
                self.fixedSequenceLength = shape[1].intValue
            } else {
                self.fixedSequenceLength = nil
            }

            // Embedding dimension: HF config.json hidden_size, else output shape,
            // else BERT-base fallback.
            let configURL = bundleDir.appendingPathComponent("config.json")
            if let hiddenSize = HFSemanticEmbeddingProvider.readHiddenSize(from: configURL) {
                self.embeddingDimension = hiddenSize
            } else if let outputDesc = declaredOutputs[self.lastHiddenStateName],
                let shape = outputDesc.multiArrayConstraint?.shape,
                shape.count == 3, shape[2].intValue > 0
            {
                self.embeddingDimension = shape[2].intValue
            } else {
                self.embeddingDimension = HFSemanticEmbeddingProvider.defaultDimensionGuess
            }
        }

        public func embed(snippet: String) async throws -> [Float] {
            // Tokenize with the model's own WordPiece vocabulary (plus the
            // model's special tokens). Cap to the model's fixed length or maxLength.
            var ids = tokenizer.encode(text: snippet)
            let effectiveMax = fixedSequenceLength ?? maxLength
            if ids.count > effectiveMax {
                ids = Array(ids.prefix(effectiveMax))
            }
            let realTokenCount = ids.count
            guard realTokenCount > 0 else {
                throw SemanticEmbeddingError.inferenceFailed(reason: "tokenizer produced an empty sequence")
            }
            let sequenceLength = fixedSequenceLength ?? realTokenCount

            // Build every Int32 input through one helper: attention mask is 1 for
            // real tokens and 0 for padding; ids pad with 0.
            var features: [String: MLFeatureValue] = [
                inputIDsName: MLFeatureValue(
                    multiArray: try MLInt32Input.make(length: sequenceLength) {
                        $0 < realTokenCount ? Int32(ids[$0]) : 0
                    }
                ),
                attentionMaskName: MLFeatureValue(
                    multiArray: try MLInt32Input.make(length: sequenceLength) { $0 < realTokenCount ? 1 : 0 }
                ),
            ]
            if acceptsTokenTypeIDs, let name = tokenTypeIDsName {
                features[name] = MLFeatureValue(
                    multiArray: try MLInt32Input.make(length: sequenceLength) { _ in 0 }
                )
            }
            if acceptsPositionIDs, let name = positionIDsName {
                features[name] = MLFeatureValue(
                    multiArray: try MLInt32Input.make(length: sequenceLength) { Int32($0) }
                )
            }

            let output: any MLFeatureProvider
            do {
                let input = try MLDictionaryFeatureProvider(dictionary: features)
                output = try await model.prediction(from: input)
            } catch {
                throw SemanticEmbeddingError.inferenceFailed(reason: "\(error)")
            }

            guard let lastHidden = output.featureValue(for: lastHiddenStateName)?.multiArrayValue else {
                throw SemanticEmbeddingError.inferenceFailed(
                    reason: "model output missing '\(lastHiddenStateName)' multi-array"
                )
            }
            return try pool(lastHidden, sequenceLength: sequenceLength, realTokenCount: realTokenCount)
        }

        // MARK: - Private

        private let model: MLModel
        private let tokenizer: WordPieceTokenizer
        private let maxLength: Int
        private let inputIDsName: String
        private let attentionMaskName: String
        private let tokenTypeIDsName: String?
        private let positionIDsName: String?
        private let lastHiddenStateName: String
        private let acceptsTokenTypeIDs: Bool
        private let acceptsPositionIDs: Bool
        private let fixedSequenceLength: Int?
        private static let defaultDimensionGuess = 768

        /// Mean-pool the model output over real tokens. Accepts pre-pooled
        /// `(1, D)` (used directly) or per-token `(1, T, D)` (averaged over the
        /// real tokens, skipping padding). Reads via MLMultiArray's element
        /// subscript so no unsafe pointer is taken; `.floatValue` converts any
        /// numeric output dtype.
        private func pool(
            _ lastHidden: MLMultiArray,
            sequenceLength: Int,
            realTokenCount: Int
        ) throws -> [Float] {
            let shape = lastHidden.shape.map(\.intValue)
            if shape.count == 2, shape[0] == 1, shape[1] > 0 {
                let dimension = shape[1]
                var pooled = [Float](repeating: 0, count: dimension)
                for d in 0..<dimension { pooled[d] = lastHidden[d].floatValue }
                return pooled
            }
            guard shape.count == 3, shape[0] == 1, shape[1] == sequenceLength else {
                throw SemanticEmbeddingError.inferenceFailed(
                    reason: "unexpected \(lastHiddenStateName) shape: \(shape) for seqLen=\(sequenceLength)"
                )
            }
            let dimension = shape[2]
            var pooled = [Float](repeating: 0, count: dimension)
            for t in 0..<realTokenCount {
                let base = t * dimension
                for d in 0..<dimension { pooled[d] += lastHidden[base + d].floatValue }
            }
            let scale = 1.0 / Float(realTokenCount)
            for d in 0..<dimension { pooled[d] *= scale }
            return pooled
        }

        // TODO(deferred): `embedTokens(snippet:)` (per-token, L2-normalized,
        // padding-stripped output) fed the MaxSim late-interaction reranker in
        // SwiftStaticAnalysis. Re-add it here when that reranker returns
        // (see SemanticThresholds' deferred-reranker note).

        /// `.mlpackage` first, then `.mlmodelc`, one level deep in `dir`.
        private static func findModel(in dir: URL) -> URL? {
            guard
                let contents = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil
                )
            else { return nil }
            for url in contents where url.pathExtension == "mlpackage" { return url }
            for url in contents where url.pathExtension == "mlmodelc" { return url }
            return nil
        }

        private struct HFConfig: Decodable {
            let hidden_size: Int?
            let d_model: Int?
        }

        /// Read `hidden_size` (or T5 `d_model`) from a HF `config.json`.
        private static func readHiddenSize(from configURL: URL) -> Int? {
            guard let data = try? Data(contentsOf: configURL),
                let config = try? AemiJSON.JSONDecoder().decode(HFConfig.self, from: [UInt8](data))
            else { return nil }
            return config.hidden_size ?? config.d_model
        }
    }

    extension HFSemanticEmbeddingProvider {
        /// Runs one tiny prediction to find out whether `model` can actually execute
        /// on the compute units it was loaded with — Core ML defers that
        /// incompatibility to prediction time.
        fileprivate static func probeSucceeds(
            _ model: MLModel,
            inputIDsName: String,
            attentionMaskName: String,
            tokenTypeIDsName: String?,
            positionIDsName: String?
        ) -> Bool {
            let declaredInputs = Set(model.modelDescription.inputDescriptionsByName.keys)
            guard declaredInputs.contains(inputIDsName) else { return false }
            let length = 4
            guard
                let ids = try? MLInt32Input.make(length: length, { _ in 1 }),
                let mask = try? MLInt32Input.make(length: length, { _ in 1 })
            else { return false }
            var features: [String: MLFeatureValue] = [
                inputIDsName: MLFeatureValue(multiArray: ids)
            ]
            if declaredInputs.contains(attentionMaskName) {
                features[attentionMaskName] = MLFeatureValue(multiArray: mask)
            }
            for optional in [tokenTypeIDsName, positionIDsName] {
                guard let name = optional, declaredInputs.contains(name),
                    let zeros = try? MLInt32Input.make(length: length, { _ in 0 })
                else { continue }
                features[name] = MLFeatureValue(multiArray: zeros)
            }
            guard let provider = try? MLDictionaryFeatureProvider(dictionary: features) else {
                return false
            }
            return (try? model.prediction(from: provider)) != nil
        }
    }

    // MARK: - HFProviderError

    private enum HFProviderError: Error, CustomStringConvertible {
        case noModel(String)

        var description: String {
            switch self {
            case .noModel(let path): "no .mlpackage or .mlmodelc found in \(path)"
            }
        }
    }
#endif
