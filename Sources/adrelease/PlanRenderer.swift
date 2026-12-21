import AdReleaseKit
import Foundation

/// Renders a `ReleasePlan` for humans (the default, what the skill's approval gate shows) or as canonical
/// JSON (consumed by the resume ledger). The JSON is a direct encoding of the `ReleasePlan` artefact; the
/// text form is a pure projection — display strings are derived here, never baked into the model.
enum PlanRenderer {
    static func text(_ plan: ReleasePlan) -> String {
        var lines: [String] = []
        lines.append("adrelease plan — seeds: \(plan.seeds.map(\.description).joined(separator: ", "))")
        lines.append("\(plan.nodes.count) package(s) affected · topo order · READ-ONLY (no mutations)")
        lines.append("")
        lines.append(
            "  "
                + column("#", 3)
                + column("package", 22)
                + column("role", 16)
                + column("propagation", 22)
                + "incoming internal edges")
        for node in plan.nodes {
            let edges =
                node.incomingInternalEdges.isEmpty
                ? "—"
                : node.incomingInternalEdges
                    .map { "\($0.dependency) (\($0.requirement.displayKind))" }
                    .joined(separator: ", ")
            let propagation = node.propagation.label + (node.propagation == .structuralRewriteRequired ? " ⚠" : "")
            lines.append(
                "  "
                    + column("\(node.order)", 3)
                    + column(node.id.description, 22)
                    + column(node.classification.label, 16)
                    + column(propagation, 22)
                    + edges)
        }
        lines.append("")
        lines.append(
            plan.hasStructuralBlocker
                ? "⚠ Structural blocker present. Manual resolution required.\n"
                    + blockingEdgeDetail(plan)
                : "No structural blockers. Approve to proceed (handled by the release skill).")
        return lines.joined(separator: "\n")
    }

    /// Formats only. The set of blocking edges is derived by `ReleasePlan`, which owns the blocker
    /// predicate, so this cannot drift from what actually blocked.
    private static func blockingEdgeDetail(_ plan: ReleasePlan) -> String {
        plan.blockingEdges
            .map { blocking in
                let cause =
                    if let detail = blocking.edge.unwritableDetail {
                        "declaration is not safely editable: \(detail)"
                    } else {
                        "not a from: caret, so the cascade cannot bump it."
                    }
                return "    \(blocking.node) <- \(blocking.edge.dependency) "
                    + "(\(blocking.edge.requirement.displayKind)): \(cause)"
            }
            .joined(separator: "\n")
    }

    static func json(_ plan: ReleasePlan) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(plan)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func column(_ value: String, _ width: Int) -> String {
        // Pad by Character count; good enough for ASCII ids and labels.
        guard value.count < width else { return value + " " }
        return value + String(repeating: " ", count: width - value.count)
    }
}
