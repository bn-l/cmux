import Foundation

/// `cmux skills`: prints agent skills bundled with the app.
///
/// A skill is a folder in `Resources/agent-skills/<name>/` with a `SKILL.md`
/// whose front matter has `name` and `description`, plus any files it refers
/// to. Adding a folder adds a skill; nothing here lists them by name.
extension CMUXCLI {
    struct BundledAgentSkill {
        let name: String
        let description: String
        let directory: URL
    }

    static let agentSkillsResourcePath = "agent-skills"

    func runSkillsCommand(commandArgs: [String], jsonOutput: Bool) throws {
        let arguments = commandArgs.filter { $0 != "--json" }
        let wantsJSON = jsonOutput || commandArgs.contains("--json")
        let subcommand = arguments.first ?? "list"
        let operands = Array(arguments.dropFirst())
        switch subcommand {
        case "list":
            try requireOperands(operands, count: 0, usage: "cmux skills list [--json]")
            try printSkillList(try bundledAgentSkills(), json: wantsJSON)
        case "show":
            guard (1...2).contains(operands.count) else {
                throw CLIError(message: skillsText("cli.skills.showUsage", "Usage: cmux skills show <name> [<file>]"), exitCode: 2)
            }
            let skill = try bundledAgentSkill(named: operands[0])
            let fileURL = try skillFileURL(in: skill, relativePath: operands.count == 2 ? operands[1] : "SKILL.md")
            FileHandle.standardOutput.write(try Data(contentsOf: fileURL))
        case "files":
            try requireOperands(operands, count: 1, usage: "cmux skills files <name> [--json]")
            let files = try skillFiles(in: try bundledAgentSkill(named: operands[0]))
            if wantsJSON {
                print(jsonString(files))
            } else {
                files.forEach { print($0) }
            }
        default:
            throw CLIError(
                message: String(
                    format: skillsText("cli.skills.unknownSubcommand", "Unknown skills subcommand '%@'. Run 'cmux skills --help'."),
                    subcommand
                ),
                exitCode: 2
            )
        }
    }

    func skillsUsage() -> String {
        String(localized: "cli.skills.usage", defaultValue: """
        Usage: cmux skills [list] [--json]
               cmux skills show <name> [<file>]
               cmux skills files <name> [--json]

        Print agent skills bundled with cmux. A skill is instructions an agent
        reads before doing a task, such as making a Markdown viewer theme. Pipe
        or redirect the output; files are printed exactly as stored.

        Subcommands:
          list                List bundled skills with their descriptions (default)
          show <name>         Print the skill's SKILL.md
          show <name> <file>  Print another file from the skill, e.g. references/format.md
          files <name>        List the files a skill contains

        Examples:
          cmux skills
          cmux skills show markdown-themes
          cmux skills show markdown-themes sample.md > /tmp/theme-sample.md
        """)
    }

    // MARK: - Discovery

    func bundledAgentSkills() throws -> [BundledAgentSkill] {
        guard let root = bundledResourceDirectory(Self.agentSkillsResourcePath) else {
            throw CLIError(message: skillsText(
                "cli.skills.directoryMissing",
                "This cmux build has no bundled agent skills (Resources/agent-skills not found)."
            ))
        }
        let entries = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return entries.compactMap { directory -> BundledAgentSkill? in
            let skillFile = directory.appendingPathComponent("SKILL.md")
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let text = try? String(contentsOf: skillFile, encoding: .utf8) else { return nil }
            let frontMatter = Self.skillFrontMatter(text)
            return BundledAgentSkill(
                name: directory.lastPathComponent,
                description: frontMatter["description"] ?? "",
                directory: directory
            )
        }
        .sorted { $0.name < $1.name }
    }

    /// `key: value` pairs between the opening and closing `---` lines, with
    /// surrounding quotes removed from values.
    static func skillFrontMatter(_ text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return [:] }
        var values: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    private func bundledAgentSkill(named name: String) throws -> BundledAgentSkill {
        let skills = try bundledAgentSkills()
        guard let skill = skills.first(where: { $0.name == name }) else {
            throw CLIError(message: String(
                format: skillsText("cli.skills.unknownSkill", "No bundled skill named '%@'. Available: %@"),
                name,
                skills.map(\.name).joined(separator: ", ")
            ))
        }
        return skill
    }

    /// The file at `relativePath` inside the skill's folder. Refuses absolute
    /// paths, `..` components, symlinks that lead out of the folder, and
    /// anything that is not a regular file.
    private func skillFileURL(in skill: BundledAgentSkill, relativePath: String) throws -> URL {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        let root = skill.directory.resolvingSymlinksInPath().standardizedFileURL
        let candidate = root.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
        let isInside = !relativePath.hasPrefix("/")
            && !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            && candidate.path.hasPrefix(root.path + "/")
        let isRegularFile = (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        guard isInside, isRegularFile else {
            throw CLIError(message: String(
                format: skillsText("cli.skills.unknownFile", "Skill '%@' has no file '%@'. Files: %@"),
                skill.name,
                relativePath,
                ((try? skillFiles(in: skill)) ?? []).joined(separator: ", ")
            ))
        }
        return candidate
    }

    /// Paths of the skill's regular files relative to its folder, sorted.
    private func skillFiles(in skill: BundledAgentSkill) throws -> [String] {
        let root = skill.directory.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return enumerator.compactMap { item -> String? in
            guard let url = item as? URL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
        }
        .sorted()
    }

    private func printSkillList(_ skills: [BundledAgentSkill], json: Bool) throws {
        if json {
            print(jsonString(skills.map { ["name": $0.name, "description": $0.description] }))
            return
        }
        let width = skills.map(\.name.count).max() ?? 0
        for skill in skills {
            print(skill.name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + skill.description)
        }
    }

    private func requireOperands(_ operands: [String], count: Int, usage: String) throws {
        guard operands.count == count else {
            throw CLIError(message: String(format: skillsText("cli.skills.usageLine", "Usage: %@"), usage), exitCode: 2)
        }
    }

    private func skillsText(_ key: StaticString, _ defaultValue: String) -> String {
        String(localized: key, defaultValue: String.LocalizationValue(stringLiteral: defaultValue))
    }
}
