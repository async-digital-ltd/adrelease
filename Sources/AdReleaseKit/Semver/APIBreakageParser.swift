/// Parses `swift package diagnose-api-breaking-changes` output into an `APIBreakageReport`. Pure, so
/// it is unit-tested off captured fixtures with no subprocess. The digester signals breaks with lines
/// containing `API breakage:`; a clean exit with no such lines means no breaks; a non-zero exit with
/// no breakage lines (tool error, or no baseline tag) is *inconclusive* — not the same as "no breaks".
public enum APIBreakageParser {
    public static func parse(
        stdout: String,
        stderr: String,
        exitCode: Int32,
        baselineTag: String
    ) -> APIBreakageReport {
        let combined = stdout + "\n" + stderr
        let breakages =
            combined
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map(String.init)
            .filter { containsSubstring($0, "API breakage:") }

        if !breakages.isEmpty {
            return APIBreakageReport(
                hasBreakingChanges: true, breakages: breakages, baselineTag: baselineTag, wasInconclusive: false)
        }
        if exitCode == 0 {
            return APIBreakageReport(
                hasBreakingChanges: false, breakages: [], baselineTag: baselineTag, wasInconclusive: false)
        }
        return APIBreakageReport(
            hasBreakingChanges: false, breakages: [], baselineTag: baselineTag, wasInconclusive: true)
    }

    /// Foundation-free substring search (`String.range(of:)` is Foundation).
    static func containsSubstring(_ haystack: String, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        var index = haystack.startIndex
        while index < haystack.endIndex {
            if haystack[index...].hasPrefix(needle) { return true }
            index = haystack.index(after: index)
        }
        return false
    }
}
