import XCTest

enum BundledCLITestSupport {
    static func bundledCLIPath(
        for bundleClass: AnyClass,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> String {
        try bundledCLIURL(for: bundleClass, file: file, line: line).path
    }

    static func bundledCLIURL(
        for bundleClass: AnyClass,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        let fileManager = FileManager.default
        let appBundleURL = Bundle(for: bundleClass)
            .bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let expectedCLIURL = appBundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("cmux", isDirectory: false)

        if fileManager.isExecutableFile(atPath: expectedCLIURL.path) {
            return expectedCLIURL
        }

        let enumerator = fileManager.enumerator(
            at: appBundleURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        while let item = enumerator?.nextObject() as? URL {
            guard item.lastPathComponent == "cmux",
                  item.path.contains(".app/Contents/Resources/bin/cmux"),
                  fileManager.isExecutableFile(atPath: item.path) else { continue }
            return item
        }

        let message = "Bundled cmux CLI not found at \(expectedCLIURL.path)"
        XCTFail(message, file: file, line: line)
        throw NSError(domain: "cmux.tests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: message,
        ])
    }
}

final class BundledCLILinkageTests: XCTestCase {
    deinit {}

    func testBundledCLIDoesNotDependOnPrivateRPathFrameworks() throws {
        let cliURL = try bundledCLIURL()
        let linkedLibraries = try linkedLibraries(for: cliURL)
        // Xcode links a target's automatic SwiftPM products as dynamic
        // <Name>_<hash>_PackageProduct.framework variants under build-for-testing, so the
        // helper in a test-built app bundle picks those up even though a plain Debug or
        // Release build links the same products statically. Those names are
        // toolchain-generated and never appear in a shipped bundle. A dependency that would
        // abort dyld keeps its real framework name (the v0.64.1 crash was
        // @rpath/Sentry.framework, from the Sentry-Dynamic product) and still fails here.
        let privateRPathFrameworks = linkedLibraries.filter {
            $0.hasPrefix("@rpath/")
                && $0.contains(".framework/")
                && !$0.contains("_PackageProduct.framework/")
        }
        // The test-build-only package frameworks must still resolve through the helper's own
        // LC_RPATH entries, or dyld would abort the helper in this very bundle.
        let rpaths = try runPathSearchPaths(for: cliURL)
        let unresolvedPackageFrameworks = linkedLibraries
            .filter { $0.hasPrefix("@rpath/") && $0.contains("_PackageProduct.framework/") }
            .filter { library in
                let relativePath = String(library.dropFirst("@rpath/".count))
                return !rpaths.contains { rpath in
                    FileManager.default.fileExists(atPath: (rpath as NSString).appendingPathComponent(relativePath))
                }
            }
        XCTAssertEqual(
            unresolvedPackageFrameworks,
            [],
            "Package frameworks linked by the test-built helper must resolve through its LC_RPATH entries \(rpaths)"
        )

        XCTAssertEqual(
            privateRPathFrameworks,
            [],
            "The bundled cmux CLI is copied into Contents/Resources/bin as a standalone helper. Private @rpath framework dependencies abort in dyld before CLI code can run."
        )
    }

    private func bundledCLIURL() throws -> URL {
        try BundledCLITestSupport.bundledCLIURL(for: Self.self)
    }

    /// The helper's LC_RPATH entries with `@executable_path` expanded.
    private func runPathSearchPaths(for executableURL: URL) throws -> [String] {
        let output = try otoolOutput(arguments: ["-l", executableURL.path])
        let executableDirectory = executableURL.deletingLastPathComponent().path
        var rpaths: [String] = []
        var inRPathCommand = false
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("cmd ") {
                inRPathCommand = line == "cmd LC_RPATH"
            } else if inRPathCommand, line.hasPrefix("path "),
                      let path = line.dropFirst("path ".count).components(separatedBy: " (offset").first {
                rpaths.append(path.replacingOccurrences(of: "@executable_path", with: executableDirectory))
            }
        }
        return rpaths
    }

    private func otoolOutput(arguments: [String]) throws -> String {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: outputData, encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "otool \(arguments) failed: \(output)")
        return output
    }

    private func linkedLibraries(for executableURL: URL) throws -> [String] {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        process.arguments = ["-L", executableURL.path]
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        try process.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: outputData, encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "otool failed: \(output)")

        return output
            .split(separator: "\n")
            .dropFirst()
            .compactMap { line -> String? in
                line.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: " ")
                    .first
                    .map(String.init)
            }
    }
}
