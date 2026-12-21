import AdReleaseKit

/// Renders a `CascadeReport` for the terminal — the released tags + PRs, and on a halt the reason and
/// what was therefore not attempted. A pure projection of the report.
enum ExecuteRenderer {
    static func text(_ report: CascadeReport, ledgerPath: String) -> String {
        var lines: [String] = []
        lines.append(
            report.didComplete
                ? "✓ Cascade complete — \(report.released.count) package(s) released."
                : "✗ Cascade halted.")

        for node in report.released {
            lines.append("  released \(node.id) \(node.version) — \(node.pullRequestURL)")
        }

        if let halt = report.halt {
            lines.append("")
            lines.append("HALT on \(halt.node): \(halt.reason.rawValue) after \(halt.attemptsUsed) attempt(s).")
            if !halt.lastRationale.isEmpty {
                lines.append("  \(halt.lastRationale)")
            }
            if !report.abandoned.isEmpty {
                lines.append("  not attempted: \(report.abandoned.map(\.description).joined(separator: ", "))")
            }
            lines.append("  (resume: re-run the same command — completed nodes are skipped.)")
        }

        lines.append("")
        lines.append(report.didComplete ? "ledger retired: \(ledgerPath)" : "ledger: \(ledgerPath)")
        return lines.joined(separator: "\n")
    }
}
