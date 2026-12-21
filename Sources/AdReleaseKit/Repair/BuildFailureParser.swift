/// Parses `swift build` / compiler diagnostic output into the structured `[BuildFailure]` the repair
/// seam consumes. `VerificationResult` carries a `combinedLog: String` and `RepairRequest.failures`
/// wants `[BuildFailure]`. This is the bridge between them.
///
/// Stdlib-only (AdReleaseKit imports no Foundation): a line scan, not a regex. It recognises the
/// canonical Clang/Swift diagnostic form
///
///     <path>:<line>:<col>: error: <message>
///
/// the column being optional. Only `error:` diagnostics become failures — `warning:` / `note:` lines
/// are skipped, and so are linker/driver errors that carry no file location (the repairer edits
/// source, so a failure with no editable file is not actionable). Identical `(file, line, message)`
/// diagnostics are collapsed, since a single break is reported once per importing file by the driver.
public enum BuildFailureParser {
    /// Parse `log` into failures. When `packagePath` is supplied, absolute paths under it are made
    /// repo-relative (the repairer's editable-file allow-list is keyed on repo-relative paths).
    public static func parse(_ log: String, relativeTo packagePath: String? = nil) -> [BuildFailure] {
        let prefix = packagePath.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        var failures: [BuildFailure] = []
        var seen: Set<String> = []
        for line in log.split(whereSeparator: \.isNewline) {
            guard let failure = parseLine(line, strippingPrefix: prefix) else { continue }
            // Dedup on the identity the repairer reasons over; the column/snippet are incidental.
            let key = "\(failure.file)\u{1}\(failure.line)\u{1}\(failure.message)"
            if seen.insert(key).inserted {
                failures.append(failure)
            }
        }
        return failures
    }

    private static func parseLine(_ line: Substring, strippingPrefix prefix: String?) -> BuildFailure? {
        guard let marker = line.firstRange(of: ": error: ") else { return nil }
        let message = trimmed(line[marker.upperBound...])
        guard !message.isEmpty else { return nil }

        // The location is everything before the marker: "<path>:<line>:<col>" or "<path>:<line>".
        // Peel the trailing numeric components — a path may itself contain ':' on exotic systems, so
        // rebuild it from whatever is left rather than assuming `parts[0]`.
        let location = line[line.startIndex..<marker.lowerBound]
        var parts = location.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }

        var column: Int?
        if parts.count >= 3, let parsedColumn = Int(parts[parts.count - 1]),
            Int(parts[parts.count - 2]) != nil {
            // Two trailing numbers ⇒ line:col. (Guard the second-to-last is numeric too, so a path
            // ending in a number — "lib/v2:10: error:" — is read as path+line, not line+col.)
            column = parsedColumn
            parts.removeLast()
        }
        guard let lineNumber = Int(parts.removeLast()), !parts.isEmpty else { return nil }

        var file = parts.joined(separator: ":")
        if let prefix, file.hasPrefix(prefix) {
            file = String(file.dropFirst(prefix.count))
        }
        guard !file.isEmpty else { return nil }

        return BuildFailure(file: file, line: lineNumber, column: column, message: message)
    }

    /// Trim leading/trailing ASCII whitespace without Foundation's `trimmingCharacters`.
    private static func trimmed(_ text: Substring) -> String {
        var slice = text
        while let first = slice.first, isWhitespace(first) { slice = slice.dropFirst() }
        while let last = slice.last, isWhitespace(last) { slice = slice.dropLast() }
        return String(slice)
    }

    private static func isWhitespace(_ character: Character) -> Bool {
        character == " " || character == "\t" || character == "\r" || character == "\n"
    }
}
