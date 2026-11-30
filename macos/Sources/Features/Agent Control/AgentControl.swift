import Foundation

/// Lets agents in the terminals control panes through the MCP server of the core (`src/oy/mcp.zig`).
///
/// Every terminal gets its own token in `OY_MCP_TOKEN`. The agents only need to know the server once:
/// a menu item adds it to Claude Code and Codex with their own commands, so their config files stay
/// theirs.
enum AgentControl {
    /// The port and name, the same as `default_port` in `src/oy/mcp.zig`: a debug build runs next to a
    /// release one without taking its port or its agent config entry.
    static var isDebugBuild: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".debug") ?? false }

    static var serverName: String { isDebugBuild ? "oy-debug" : "oy" }

    static var port: Int {
        if let text = ProcessInfo.processInfo.environment["OY_MCP_PORT"], let port = Int(text) { return port }
        return isDebugBuild ? 47502 : 47501
    }

    static var url: String { "http://127.0.0.1:\(port)/mcp" }

    static let tokenVariable = "OY_MCP_TOKEN"

    struct Agent {
        let name: String
        let command: String
        /// Shell lines that add the server, replacing an older entry.
        let setup: String
    }

    static func agents(name: String = serverName, url: String = url) -> [Agent] {
        [
            Agent(
                name: "Claude Code",
                command: "claude",
                // Claude Code expands ${VAR} in headers when it connects, so each session sends the
                // token of its own terminal.
                setup: """
                    claude mcp remove --scope user \(name) >/dev/null 2>&1
                    claude mcp add --scope user --transport http \(name) \(url) \
                    --header 'Authorization: Bearer ${\(tokenVariable)}'
                    """),
            Agent(
                name: "Codex",
                command: "codex",
                setup: """
                    codex mcp remove \(name) >/dev/null 2>&1
                    codex mcp add \(name) --url \(url) --bearer-token-env-var \(tokenVariable)
                    """),
        ]
    }

    /// One shell script that sets up every agent it finds and prints the names of those it set up.
    static func setupScript(agents: [Agent] = agents()) -> String {
        agents.map { agent in
            """
            if command -v \(agent.command) >/dev/null 2>&1; then
            \(agent.setup) && echo '\(agent.name)'
            fi
            """
        }.joined(separator: "\n")
    }

    /// Run the setup in the user's login shell, where the agents are on the PATH.
    /// Returns the names of the agents that were set up.
    static func install() throws -> [String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", setupScript()]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        removeOldSkill()

        let names = Set(agents().map(\.name))
        return (String(bytes: data, encoding: .utf8) ?? "")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { names.contains($0) }
    }

    /// Before the MCP server, Oy installed an `oy-panes` skill that split through AppleScript.
    static let oldSkillMarker = "<!-- Installed by Oy."

    static func removeOldSkill(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        for folder in [".claude/skills/oy-panes", ".agents/skills/oy-panes"] {
            let dir = home.appendingPathComponent(folder)
            let file = dir.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  text.contains(oldSkillMarker) else { continue }
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
