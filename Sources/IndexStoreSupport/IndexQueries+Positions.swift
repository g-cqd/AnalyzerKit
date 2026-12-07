#if canImport(IndexStoreDB)
    extension IndexQueries {
        /// One file's occurrences, found by where they are: a tool that knows a place from the syntax tree (a call, a
        /// member access) asks what the compiler recorded there. Built once per file from ``occurrences(inFile:)``.
        public struct FilePositions: Sendable {
            private let byLine: [Int: [Occurrence]]

            init(_ occurrences: [Occurrence]) {
                var byLine: [Int: [Occurrence]] = [:]
                for occurrence in occurrences { byLine[occurrence.line, default: []].append(occurrence) }
                self.byLine = byLine.mapValues { $0.sorted { ($0.column, $0.usr) < ($1.column, $1.usr) } }
            }

            /// The occurrences on `line`, by column.
            public func occurrences(line: Int) -> [Occurrence] { byLine[line] ?? [] }

            /// The occurrences that start at `line` and UTF-8 `column` (1-based): one symbol usually, more where the
            /// compiler records several there (an implicit initializer and its type).
            public func occurrences(line: Int, column: Int) -> [Occurrence] {
                occurrences(line: line).filter { $0.column == column }
            }
        }

        /// The occurrences the store records in `file`, ready to be looked up by line and column.
        public func positions(inFile file: String) -> FilePositions {
            FilePositions(occurrences(inFile: file))
        }
    }
#endif
