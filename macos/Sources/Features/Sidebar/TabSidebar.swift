import AppKit
import GhosttyKit

/// The tab sidebar replaces the native tab bar. Tabs stay native macOS tabs; the
/// sidebar lists them by group.
enum TabSidebar {
    static let needsRefresh = Notification.Name("TabSidebarNeedsRefresh")

    private static let shownKey = "TabSidebarShown"
    private static let widthKey = "TabSidebarWidth"
    private static var refreshScheduled = false

    static let widthRange: ClosedRange<CGFloat> = 140...400

    static var isShown: Bool {
        get { UserDefaults.ghostty.object(forKey: shownKey) as? Bool ?? true }
        set { UserDefaults.ghostty.set(newValue, forKey: shownKey) }
    }

    static var width: CGFloat {
        get {
            let stored = UserDefaults.ghostty.object(forKey: widthKey) as? Double ?? 220
            return clamp(CGFloat(stored))
        }
        set { UserDefaults.ghostty.set(Double(clamp(newValue)), forKey: widthKey) }
    }

    private static func clamp(_ width: CGFloat) -> CGFloat {
        min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }

    /// The sidebar needs native tabs and an ordinary titlebar.
    static func isAvailable(in window: NSWindow?) -> Bool {
        guard let window = window as? TerminalWindow,
              let appDelegate = NSApp.delegate as? AppDelegate,
              appDelegate.ghostty.config.windowDecorations else { return false }

        if window is HiddenTitlebarTerminalWindow { return false }
        if window is TitlebarTabsVenturaTerminalWindow { return false }
#if compiler(>=6.2)
        if #available(macOS 26.0, *), window is TitlebarTabsTahoeTerminalWindow { return false }
#endif

        return true
    }

    static func isVisible(in window: NSWindow?) -> Bool {
        isShown && isAvailable(in: window)
    }

    /// Redraws the sidebars on the next turn of the main queue. Calls made before
    /// then are merged.
    static func setNeedsRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async {
            refreshScheduled = false
            NotificationCenter.default.post(name: needsRefresh, object: nil)
        }
    }

    static func toggle() {
        isShown.toggle()
        for controller in TerminalController.all {
            guard let window = controller.window else { continue }
            updateTabBar(of: window)
        }
        setNeedsRefresh()
    }

    /// Hides the native tab bar while the sidebar stands in for it.
    static func updateTabBar(of window: NSWindow) {
        for accessory in window.titlebarAccessoryViewControllers
        where accessory.identifier == TerminalWindow.tabBarIdentifier {
            accessory.isHidden = isVisible(in: window)
        }
    }

    // MARK: Tabs

    /// The controllers of all tabs that share a window with the given one, in tab order.
    static func controllers(in window: NSWindow) -> [TerminalController] {
        (window.tabbedWindows ?? [window]).compactMap {
            $0.windowController as? TerminalController
        }
    }

    static func lastWindow(of group: SidebarGroup, in window: NSWindow) -> NSWindow? {
        controllers(in: window).last { $0.sidebarGroup === group }?.window
    }

    static func select(_ controller: TerminalController) {
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a tab after the last tab of the group, inheriting from that tab what
    /// a new tab normally inherits.
    static func newTab(in group: SidebarGroup, from controller: TerminalController) {
        guard let window = controller.window,
              let parent = lastWindow(of: group, in: window),
              let parentController = parent.windowController as? TerminalController else { return }
        open(group, from: parentController)
    }

    /// Opens a tab in a new group at the end of the sidebar.
    static func newGroup(from controller: TerminalController) {
        open(SidebarGroup(), from: controller)
    }

    private static func open(_ group: SidebarGroup, from parent: TerminalController) {
        let surface = parent.focusedSurface ?? parent.surfaceTree.root?.leftmostLeaf()
        let config = surface?.surface.map {
            Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_TAB))
        }

        _ = TerminalController.newTab(
            parent.ghostty,
            from: parent.window,
            withBaseConfig: config,
            group: group)
    }

    /// Moves a tab to the end of a group and selects it.
    static func move(_ controller: TerminalController, to group: SidebarGroup) {
        guard controller.sidebarGroup !== group else { return }
        move(controller, to: group, before: nil)
        select(controller)
    }

    /// Moves a tab into a group, before `next` or to the end of the group. The
    /// selected tab stays selected.
    static func move(
        _ controller: TerminalController,
        to group: SidebarGroup,
        before next: TerminalController?
    ) {
        guard let window = controller.window else { return }

        let all = controllers(in: window)
        let order = SidebarLayout.order(
            all.compactMap(\.window),
            keys: all.map(\.sidebarGroup.id),
            moving: window,
            to: group.id,
            before: next?.window)

        controller.sidebarGroup = group
        reorder(window.tabGroup, to: order)
        controller.relabelTabs()
    }

    /// Puts the native tabs in the given order. The selected window is never
    /// taken out of the tab group, which would show another tab for a moment:
    /// the other windows move around it.
    private static func reorder(_ tabGroup: NSWindowTabGroup?, to order: [NSWindow]) {
        guard let tabGroup,
              let selected = tabGroup.selectedWindow,
              let pivot = order.firstIndex(of: selected),
              tabGroup.windows != order else { return }

        NSAnimationContext.beginGrouping()
        defer { NSAnimationContext.endGrouping() }
        NSAnimationContext.current.duration = 0

        func place(_ window: NSWindow, nextTo anchor: NSWindow, offset: Int) {
            let windows = tabGroup.windows
            if let index = windows.firstIndex(of: anchor),
               windows.indices.contains(index + offset),
               windows[index + offset] === window { return }

            tabGroup.removeWindow(window)
            anchor.addTabbedWindowSafely(window, ordered: offset > 0 ? .above : .below)
        }

        var anchor = selected
        for window in order[(pivot + 1)...] {
            place(window, nextTo: anchor, offset: 1)
            anchor = window
        }

        anchor = selected
        for window in order[..<pivot].reversed() {
            place(window, nextTo: anchor, offset: -1)
            anchor = window
        }

        tabGroup.selectedWindow = selected
    }

    /// Called before the selected tab closes: AppKit would select the next tab,
    /// which may belong to another group while this group still has tabs.
    static func selectSibling(of controller: TerminalController) {
        guard let window = controller.window,
              let tabGroup = window.tabGroup,
              tabGroup.selectedWindow === window else { return }

        let all = controllers(in: window)
        guard let index = all.firstIndex(where: { $0 === controller }) else { return }

        let inGroup: (TerminalController) -> Bool = { $0.sidebarGroup === controller.sidebarGroup }
        guard let sibling = all[(index + 1)...].first(where: inGroup)
                ?? all[..<index].last(where: inGroup) else { return }

        sibling.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: User Actions

    static func close(_ controller: TerminalController) {
        // The confirmation sheet belongs to the tab, so show the tab first.
        if controller.surfaceTree.contains(where: { $0.needsConfirmQuit }) {
            select(controller)
        }

        controller.closeTab(nil)
    }

    static func renameTab(_ controller: TerminalController) {
        select(controller)
        controller.promptTabTitle()
    }

    static func rename(_ group: SidebarGroup, current: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Rename Group")
        alert.informativeText = String(localized: "Leave blank to name the group after its working directory.")

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.stringValue = group.name ?? current
        alert.accessoryView = textField
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = textField

        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            group.name = textField.stringValue.isEmpty ? nil : textField.stringValue
            changed(group)
        }
    }

    static func toggleCollapsed(_ group: SidebarGroup) {
        group.isCollapsed.toggle()
        changed(group)
    }

    /// Saves and redraws after a change to a group.
    private static func changed(_ group: SidebarGroup) {
        for controller in TerminalController.all where controller.sidebarGroup === group {
            controller.invalidateRestorableState()
        }
        setNeedsRefresh()
    }

    static func close(_ group: SidebarGroup, from controller: TerminalController) {
        guard let window = controller.window else { return }
        let all = controllers(in: window)
        let closing = all.filter { $0.sidebarGroup === group }
        guard !closing.isEmpty else { return }

        let closeAll = {
            // The only group is the whole window.
            if closing.count == all.count {
                controller.closeWindowImmediately()
                return
            }

            // Leave the group before closing it, so the selection does not walk
            // through the tabs that are about to close.
            if closing.contains(where: { $0.window === $0.window?.tabGroup?.selectedWindow }),
               let survivor = all.first(where: { $0.sidebarGroup !== group }) {
                select(survivor)
            }

            let undoManager = closing.first?.undoManager
            undoManager?.beginUndoGrouping()
            closing.reversed().forEach { $0.closeTabImmediately(registerRedo: false) }
            undoManager?.setActionName(String(localized: "Close Group"))
            undoManager?.endUndoGrouping()
        }

        guard closing.contains(where: { $0.surfaceTree.contains(where: { $0.needsConfirmQuit }) }) else {
            closeAll()
            return
        }

        controller.confirmClose(
            messageText: String(localized: "Close Group?"),
            informativeText: String(localized: "At least one tab in this group still has a running process. Closing the group kills it."),
            confirmButtonTitle: String(localized: "Close"),
            completion: closeAll)
    }

    // MARK: Menu

    /// Adds "New Group" next to "New Tab" and the sidebar toggle to the menu of
    /// "Change Tab Title".
    static func installMenuItems(newTab: NSMenuItem?, changeTabTitle: NSMenuItem?) {
        insert(
            NSMenuItem(title: String(localized: "New Group"), action: #selector(TerminalController.newSidebarGroup(_:)), keyEquivalent: "n"),
            after: newTab,
            symbol: "folder.badge.plus")
        insert(
            NSMenuItem(title: String(localized: "Toggle Tab Sidebar"), action: #selector(TerminalController.toggleTabSidebar(_:)), keyEquivalent: "s"),
            after: changeTabTitle,
            symbol: "sidebar.left")
    }

    private static func insert(_ item: NSMenuItem, after anchor: NSMenuItem?, symbol: String) {
        guard let anchor, let menu = anchor.menu else { return }
        item.keyEquivalentModifierMask = [.command, .control]
        item.setImageIfDesired(systemSymbolName: symbol)
        menu.insertItem(item, at: menu.index(of: anchor) + 1)
    }
}
