/// A pure string→string transform that rewrites the `from:` floor of one dependency declaration.
///
/// The dependency is located by its **exact URL string** (the verbatim `urlString` from the dumped
/// model), not by re-deriving an identity from the manifest text — the graph already keys off
/// SwiftPM's canonical identity, and a second URL→identity function would be a drift hazard. Within
/// the matched `.package(...)` span, only the digits of the single `from: "x.y.z"` token are
/// replaced, so the diff is one hunk and every other byte (other deps, formatting, comments) is
/// untouched.
///
/// Fail-closed: any ambiguity or unexpected shape throws rather than silently leaving the text
/// unedited — a no-op the cascade mistook for a successful bump would re-pin to the old range.
/// The specification of a single `from:` floor edit: which dependency, in which dependent's
/// manifest, and the floor transition.
public struct ManifestFloorEdit: Sendable {
    /// The dependency's URL. Matched against the manifest's declared `url:` literal with `.git` and
    /// trailing-slash tolerance, so the caller may pass either the source form or `dump-package`'s
    /// `urlString` (for the managed packages these are identical). Note `InternalEdge` does not carry
    /// this string, so the release driver re-threads it from the dumped manifest when building the edit.
    public let dependencyURL: String
    public let dependent: PackageID
    public let dependency: PackageID
    public let oldFloor: VersionFloor
    public let newFloor: VersionFloor

    public init(
        dependencyURL: String,
        dependent: PackageID,
        dependency: PackageID,
        oldFloor: VersionFloor,
        newFloor: VersionFloor
    ) {
        self.dependencyURL = dependencyURL
        self.dependent = dependent
        self.dependency = dependency
        self.oldFloor = oldFloor
        self.newFloor = newFloor
    }
}

public enum ManifestFloorRewrite {
    /// Locates the editable `from:` version span for `dependencyURL` within `text`, validating every
    /// shape a rewrite could not safely act on. Shared by `rewrite` (the real edit) and the plan-time
    /// declaration check, so the two can never accept a declaration the other one
    /// would reject: `dump-package` reports only the *resolved* requirement and discards the
    /// declaration's shape, so a numerically-caret edge (e.g. `.upToNextMajor(from:)` spelled out
    /// explicitly rather than the `from:` sugar) can still fail here, and the plan must see the same
    /// failure before any tag is public rather than after.
    static func locateEditableVersion(
        in text: String,
        dependencyURL: String,
        dependent: PackageID,
        dependency: PackageID
    ) throws -> (range: Range<String.Index>, floor: VersionFloor) {
        // Match the span by its declared `url:` literal, compared with `.git`/slash-tolerant
        // normalisation. This tolerates the one normalisation SwiftPM may apply (a `.git` suffix the
        // source omits, or vice-versa) without re-deriving an identity from the URL.
        let target = normalizedURL(dependencyURL)
        let matching = packageDeclarationSpans(in: text).filter { span in
            guard let declared = declaredURL(in: text, within: span) else { return false }
            return normalizedURL(declared) == target
        }

        guard let span = matching.first else {
            throw AdReleaseError.manifestEditTargetNotFound(dependent: dependent, dependency: dependency)
        }
        guard matching.count == 1 else {
            throw AdReleaseError.ambiguousDependencyDeclaration(
                dependent: dependent, dependency: dependency, count: matching.count)
        }

        // Self-defend: only a plain `from:` caret is editable. Reject a span that wraps `from:` in
        // `.upToNextMinor`/`.upToNextMajor` (network-kit co-locates a caret and an upToNextMinor edge).
        let spanText = text[span]
        guard !contains(spanText, "upToNextMinor"), !contains(spanText, "upToNextMajor") else {
            throw AdReleaseError.unexpectedDeclarationShape(
                dependent: dependent, dependency: dependency, detail: "non-caret (upToNext…) requirement")
        }

        let versionRanges = fromVersionRanges(in: text, within: span)
        guard versionRanges.count == 1, let versionRange = versionRanges.first else {
            throw AdReleaseError.unexpectedDeclarationShape(
                dependent: dependent, dependency: dependency,
                detail: "expected exactly one from: \"x.y.z\", found \(versionRanges.count)")
        }

        let foundString = String(text[versionRange])
        guard let found = VersionFloor(foundString) else {
            throw AdReleaseError.unexpectedDeclarationShape(
                dependent: dependent, dependency: dependency,
                detail: "unparseable from: version '\(foundString)'")
        }
        return (versionRange, found)
    }

    public static func rewrite(_ text: String, applying edit: ManifestFloorEdit) throws -> String {
        let (versionRange, found) = try locateEditableVersion(
            in: text, dependencyURL: edit.dependencyURL, dependent: edit.dependent, dependency: edit.dependency)
        guard found == edit.oldFloor else {
            throw AdReleaseError.floorMismatch(
                dependent: edit.dependent, dependency: edit.dependency, expected: edit.oldFloor, found: found)
        }

        var result = text
        result.replaceSubrange(versionRange, with: edit.newFloor.description)
        return result
    }

    // MARK: - Pure scanners (stdlib only, no Foundation)

    /// The span of every `.package(...)` declaration, paren-matched and string-literal aware. Works
    /// for both the inline one-liner and the multi-line form because it matches on balanced parens,
    /// not line structure.
    static func packageDeclarationSpans(in text: String) -> [Range<String.Index>] {
        let marker = ".package("
        var spans: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            if text[index...].hasPrefix(marker) {
                let openParen = text.index(index, offsetBy: marker.count - 1)  // the '('
                if let close = matchingParen(in: text, openAt: openParen) {
                    spans.append(index..<text.index(after: close))
                    index = text.index(after: close)
                    continue
                }
            }
            index = text.index(after: index)
        }
        return spans
    }

    /// The ')' matching the '(' at `openAt`, skipping string literals and `//` line comments so
    /// parens inside them are never counted.
    static func matchingParen(in text: String, openAt: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var index = openAt
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if isLineCommentStart(text, at: index) {
                index = endOfLine(text, from: index)
                continue
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Ranges of the version digits inside every top-level `from: "x.y.z"` token within `span`.
    /// String-literal and `//`-comment aware (matching `matchingParen`), so a `from:` substring
    /// inside a URL, string, or comment never produces a false match.
    static func fromVersionRanges(in text: String, within span: Range<String.Index>) -> [Range<String.Index>] {
        let marker = "from:"
        var ranges: [Range<String.Index>] = []
        var index = span.lowerBound
        var inString = false
        while index < span.upperBound {
            let character = text[index]
            if inString {
                if character == "\"" { inString = false }
                index = text.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                index = text.index(after: index)
                continue
            }
            if isLineCommentStart(text, at: index) {
                index = min(endOfLine(text, from: index), span.upperBound)
                continue
            }
            if text[index...].hasPrefix(marker) {
                var cursor = text.index(index, offsetBy: marker.count)
                while cursor < span.upperBound, isWhitespace(text[cursor]) {
                    cursor = text.index(after: cursor)
                }
                if cursor < span.upperBound, text[cursor] == "\"" {
                    let versionStart = text.index(after: cursor)
                    var end = versionStart
                    while end < span.upperBound, text[end] != "\"" {
                        end = text.index(after: end)
                    }
                    if end < span.upperBound {
                        ranges.append(versionStart..<end)
                    }
                }
                index = text.index(index, offsetBy: marker.count)
                continue
            }
            index = text.index(after: index)
        }
        return ranges
    }

    /// The `url:` literal value declared inside `span`, or nil if the span has none (e.g. a
    /// `.package(path:)` dep). String/comment aware.
    static func declaredURL(in text: String, within span: Range<String.Index>) -> String? {
        let marker = "url:"
        var index = span.lowerBound
        var inString = false
        while index < span.upperBound {
            let character = text[index]
            if inString {
                if character == "\"" { inString = false }
                index = text.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                index = text.index(after: index)
                continue
            }
            if isLineCommentStart(text, at: index) {
                index = min(endOfLine(text, from: index), span.upperBound)
                continue
            }
            if text[index...].hasPrefix(marker) {
                var cursor = text.index(index, offsetBy: marker.count)
                while cursor < span.upperBound, isWhitespace(text[cursor]) {
                    cursor = text.index(after: cursor)
                }
                guard cursor < span.upperBound, text[cursor] == "\"" else { return nil }
                let start = text.index(after: cursor)
                var end = start
                while end < span.upperBound, text[end] != "\"" {
                    end = text.index(after: end)
                }
                return end < span.upperBound ? String(text[start..<end]) : nil
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// `.git`/trailing-slash-tolerant URL normalisation for matching only (not identity derivation).
    static func normalizedURL(_ raw: String) -> String {
        var value = Substring(raw)
        while value.hasSuffix("/") { value = value.dropLast() }
        if value.hasSuffix(".git") { value = value.dropLast(4) }
        return String(value)
    }

    static func isWhitespace(_ character: Character) -> Bool {
        character == " " || character == "\n" || character == "\t" || character == "\r"
    }

    /// Substring containment via a prefix scan — stdlib only (`String.range(of:)` is Foundation).
    static func contains(_ haystack: Substring, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var index = haystack.startIndex
        while index < haystack.endIndex {
            if haystack[index...].hasPrefix(needle) { return true }
            index = haystack.index(after: index)
        }
        return false
    }

    private static func isLineCommentStart(_ text: String, at index: String.Index) -> Bool {
        guard text[index] == "/" else { return false }
        let next = text.index(after: index)
        return next < text.endIndex && text[next] == "/"
    }

    private static func endOfLine(_ text: String, from index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex, text[cursor] != "\n" {
            cursor = text.index(after: cursor)
        }
        return cursor
    }
}
