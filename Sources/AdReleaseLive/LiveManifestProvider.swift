import AdReleaseKit
import Foundation

/// The production `ManifestProvider`: reads the managed-packages config and runs
/// `swift package dump-package` per package. `dump-package` only parses a manifest, so
/// planning changes nothing. Other types in this module do write and push.
public struct LiveManifestProvider: ManifestProvider {
    private let configPath: String
    private let checkoutRoot: String

    public init(configPath: String, checkoutRoot: String) {
        self.configPath = configPath
        self.checkoutRoot = checkoutRoot
    }

    public func managedPackages() throws -> ManagedPackages {
        let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        return try JSONDecoder().decode(ManagedPackages.self, from: data)
    }

    public func manifest(for id: PackageID) throws -> DumpedManifest {
        let directory = try PackageCheckoutResolver(checkoutRoot: checkoutRoot).directory(for: id)
        let output = try runDumpPackage(packagePath: directory, id: id)
        do {
            return try JSONDecoder().decode(DumpedManifest.self, from: output)
        } catch {
            throw AdReleaseError.manifestDecodeFailed(id, detail: "\(error)")
        }
    }

    public func manifestText(for id: PackageID) throws -> String {
        let directory = try PackageCheckoutResolver(checkoutRoot: checkoutRoot).directory(for: id)
        let path = directory + "/Package.swift"
        do {
            return try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw AdReleaseError.manifestNotFound(id, searchedUnder: path)
        }
    }

    private func runDumpPackage(packagePath: String, id: PackageID) throws -> Data {
        let result = try Subprocess.run(
            "swift", ["package", "dump-package", "--package-path", packagePath])
        guard result.terminationStatus == 0 else {
            let detail = "dump-package exited \(result.terminationStatus): \(result.standardErrorText)"
            throw AdReleaseError.manifestDecodeFailed(id, detail: detail)
        }
        return result.standardOutput
    }
}
