import Foundation
import Testing
@testable import Ghostty

struct AgentControlTests {
    @Test func setupAddsTheServerWithTheTokenOfEachTerminal() {
        let script = AgentControl.setupScript(agents: AgentControl.agents(name: "oy", url: "http://127.0.0.1:1/mcp"))
        // Claude Code expands the variable itself; the shell must not.
        #expect(script.contains("--header 'Authorization: Bearer ${OY_MCP_TOKEN}'"))
        #expect(script.contains("codex mcp add oy --url http://127.0.0.1:1/mcp --bearer-token-env-var OY_MCP_TOKEN"))
        // An agent that is not installed is skipped.
        #expect(script.contains("if command -v claude >/dev/null 2>&1; then"))
        #expect(script.contains("if command -v codex >/dev/null 2>&1; then"))
    }

    @Test func setupScriptRunsInAShell() throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        // A fake claude that logs its arguments; no codex.
        let log = bin.appendingPathComponent("log")
        let fake = bin.appendingPathComponent("claude")
        try "#!/bin/sh\necho \"$@\" >> '\(log.path)'\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", AgentControl.setupScript()]
        process.environment = ["PATH": "\(bin.path):/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()

        let printed = String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        #expect(printed == "Claude Code\n")
        let calls = try String(contentsOf: log, encoding: .utf8)
        #expect(calls.contains("mcp add --scope user --transport http \(AgentControl.serverName)"))
        #expect(calls.contains("Authorization: Bearer ${OY_MCP_TOKEN}"))
    }

    @Test func removesOnlyTheOldSkillOyInstalled() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let ours = home.appendingPathComponent(".claude/skills/oy-panes")
        let theirs = home.appendingPathComponent(".agents/skills/oy-panes")
        for dir in [ours, theirs] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "---\nname: oy-panes\n---\n\(AgentControl.oldSkillMarker) Installing again overwrites this file. -->\n"
            .write(to: ours.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "---\nname: oy-panes\n---\nmine\n"
            .write(to: theirs.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        AgentControl.removeOldSkill(home: home)
        #expect(!FileManager.default.fileExists(atPath: ours.path))
        #expect(FileManager.default.fileExists(atPath: theirs.path))
    }
}
