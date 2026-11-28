import Foundation

extension CMUXCLI {
    /// The first existing directory at `relativePath` under the app's
    /// `Contents/Resources`, looked up from where this CLI runs:
    ///
    /// - inside `cmux.app/Contents/Resources/bin/` (the bundled CLI);
    /// - anywhere in a repository checkout (`Resources/` next to
    ///   `cmux.xcodeproj`);
    /// - `Bundle.main`'s resources;
    /// - the source checkout this CLI was compiled from (dev builds run from
    ///   DerivedData).
    func bundledResourceDirectory(_ relativePath: String) -> URL? {
        var candidates: [URL] = []
        if let executableURL = resolvedExecutableURL() {
            var current = executableURL.deletingLastPathComponent().standardizedFileURL
            while current.path != "/" {
                if current.lastPathComponent == "Resources" {
                    candidates.append(current.appendingPathComponent(relativePath, isDirectory: true))
                }
                if current.lastPathComponent == "Contents" {
                    candidates.append(current.appendingPathComponent("Resources/\(relativePath)", isDirectory: true))
                }
                if FileManager.default.fileExists(atPath: current.appendingPathComponent("cmux.xcodeproj/project.pbxproj").path) {
                    candidates.append(current.appendingPathComponent("Resources/\(relativePath)", isDirectory: true))
                    break
                }
                current = current.deletingLastPathComponent().standardizedFileURL
            }
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent(relativePath, isDirectory: true))
        }
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/\(relativePath)", isDirectory: true)
        )
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }?.standardizedFileURL
    }
}
