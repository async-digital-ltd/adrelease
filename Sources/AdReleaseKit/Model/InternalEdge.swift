/// A directed internal dependency edge. `dependency` is upstream (the package being
/// consumed); `dependent` is downstream (the package that declares it). A cascade flows
/// from `dependency` toward `dependent`.
public struct InternalEdge: Hashable, Sendable, Codable {
    public let dependency: PackageID
    public let dependent: PackageID
    public let requirement: DependencyRequirement

    public init(dependency: PackageID, dependent: PackageID, requirement: DependencyRequirement) {
        self.dependency = dependency
        self.dependent = dependent
        self.requirement = requirement
    }

    public var isCaret: Bool { requirement.isCaret }
}
