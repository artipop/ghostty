import AppKit

extension AppDelegate {
    /// Add the menu item that installs the skill, after the split items.
    func installAgentControlMenuItem(after anchor: NSMenuItem?) {
        guard let anchor, let menu = anchor.menu else { return }
        let item = NSMenuItem(
            title: String(localized: "Let Agents Control Panes…"),
            action: #selector(installAgentSkill(_:)),
            keyEquivalent: "")
        item.target = self
        item.setImageIfDesired(systemSymbolName: "wand.and.stars")
        menu.insertItem(item, at: menu.index(of: anchor) + 1)
    }

    @objc private func installAgentSkill(_ sender: Any?) {
        let confirm = NSAlert()
        confirm.messageText = String(localized: "Let agents control panes?")
        confirm.informativeText = String(localized: """
            Adds Oy to the tools of Claude Code and Codex. Then you can ask an agent to split the \
            terminal, switch to a pane or look at what another pane shows. Agents can't type into panes.
            """)
        confirm.addButton(withTitle: String(localized: "Add"))
        confirm.addButton(withTitle: String(localized: "Cancel"))
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        do {
            let agents = try AgentControl.install()
            let done = NSAlert()
            if agents.isEmpty {
                done.messageText = String(localized: "No agents found")
                done.informativeText = String(
                    localized: "Neither the claude nor the codex command was found in your shell.")
            } else {
                done.messageText = String(localized: "Agents can control panes")
                done.informativeText = String(
                    localized: "For \(agents.formatted(.list(type: .and))). Start a new agent session.")
            }
            done.runModal()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
