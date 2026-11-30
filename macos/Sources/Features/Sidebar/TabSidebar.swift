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

    /// The groups of a window in sidebar order, including the empty ones the
    /// user kept.
    static func layout(in window: NSWindow) -> [(group: SidebarGroup, tabs: [TerminalController])] {
        let all = controllers(in: window)

        // Closing tabs have an empty surface tree.
        let tabs = all.filter { !$0.surfaceTree.isEmpty }
        let sections = SidebarLayout.sections(tabs, by: { $0.sidebarGroup.id }).map {
            (group: $0.items[0].sidebarGroup, tabs: $0.items)
        }

        // Every tab saves the empty groups of its window, so that closing any of
        // them loses none. A group that has tabs again is not one of them.
        var empty: [SidebarGroup] = []
        for group in all.flatMap(\.emptySidebarGroups)
        where !empty.contains(where: { $0 === group }) && !tabs.contains(where: { $0.sidebarGroup === group }) {
            empty.append(group)
        }
        setEmptyGroups(empty, in: all)

        return SidebarLayout.inserting(
            empty.map { (item: (group: $0, tabs: []), position: $0.emptyPosition ?? .max) },
            into: sections)
    }

    private static func setEmptyGroups(_ groups: [SidebarGroup], in controllers: [TerminalController]) {
        for controller in controllers
        where !controller.emptySidebarGroups.elementsEqual(groups, by: ===) {
            controller.emptySidebarGroups = groups
        }
    }

    static func lastWindow(of group: SidebarGroup, in window: NSWindow) -> NSWindow? {
        controllers(in: window).last { $0.sidebarGroup === group }?.window
    }

    static func select(_ controller: TerminalController) {
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens a tab after the last tab of the group, inheriting from that tab what
    /// a new tab normally inherits. An empty group inherits from the given tab.
    static func newTab(in group: SidebarGroup, from controller: TerminalController) {
        guard let window = controller.window else { return }

        if let parent = lastWindow(of: group, in: window) {
            guard let parentController = parent.windowController as? TerminalController else { return }
            _ = open(group, from: parentController)
            return
        }

        // The group has no tab to stand next to, so put the new one in its place.
        let next = firstTab(after: group, in: window)
        guard let opened = open(group, from: controller) else { return }
        move(opened, to: group, before: next)
    }

    private static func firstTab(after group: SidebarGroup, in window: NSWindow) -> TerminalController? {
        layout(in: window)
            .drop { $0.group !== group }
            .dropFirst()
            .lazy
            .compactMap(\.tabs.first)
            .first
    }

    /// Opens a tab in a new group at the end of the sidebar.
    static func newGroup(from controller: TerminalController) {
        _ = open(SidebarGroup(), from: controller)
    }

    private static func open(_ group: SidebarGroup, from parent: TerminalController) -> TerminalController? {
        let surface = parent.focusedSurface ?? parent.surfaceTree.root?.leftmostLeaf()
        let config = surface?.surface.map {
            Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_TAB))
        }

        return TerminalController.newTab(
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

        // An empty group is not in the tab order yet: its first tab goes where
        // the sidebar shows it.
        let next = next ?? (lastWindow(of: group, in: window) == nil ? firstTab(after: group, in: window) : nil)
        if controller.sidebarGroup !== group { tabWillLeaveGroup(controller) }

        let all = controllers(in: window)
        let order = SidebarLayout.order(
            all.compactMap(\.window),
            keys: all.map(\.sidebarGroup.id),
            moving: window,
            to: group.id,
            before: next?.window)

        if controller.sidebarGroup !== group { willAddTab(to: group, in: window) }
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

    // MARK: Empty Groups

    private static var emptied: [(group: SidebarGroup, window: () -> NSWindow?)] = []

    /// A group being closed as a whole, which needs no question.
    private static weak var closingGroup: SidebarGroup?

    /// Called while the tab is still in its group, before it closes or moves to
    /// another one. If it is the last tab there, the group stays and the user is
    /// asked whether to delete it.
    static func tabWillLeaveGroup(_ controller: TerminalController) {
        let group = controller.sidebarGroup
        // Without the sidebar there are no groups to ask about.
        guard group !== closingGroup, let window = controller.window, isVisible(in: window) else { return }

        let layout = layout(in: window)
        guard let index = layout.firstIndex(where: { $0.group === group }),
              layout[index].tabs.count == 1,
              layout[index].tabs[0] === controller,
              let other = controllers(in: window).first(where: { $0 !== controller }) else { return }

        group.emptyPosition = index
        group.emptyName = TabSidebarModel.defaultName(of: controller)
        group.isCollapsed = false

        // The group still has this tab here, so add it to the list directly.
        let all = controllers(in: window)
        setEmptyGroups(controller.emptySidebarGroups.filter { $0 !== group } + [group], in: all)

        // Ask once for all the groups emptied by one action.
        if emptied.isEmpty {
            DispatchQueue.main.async(execute: askAboutEmptied)
        }
        emptied.append((group, { [weak other] in other?.window }))
        setNeedsRefresh()
    }

    private static func askAboutEmptied() {
        let pending = emptied
        emptied = []

        guard let window = pending.lazy.compactMap({ $0.window() }).first else { return }
        let selected = window.tabGroup?.selectedWindow ?? window
        let empty = layout(in: selected).filter(\.tabs.isEmpty).map(\.group)
        let groups = pending.map(\.group).filter { group in empty.contains { $0 === group } }
        guard !groups.isEmpty else { return }

        let names = groups.map { $0.name ?? $0.emptyName ?? "" }.formatted(.list(type: .and))
        let alert = NSAlert()
        alert.messageText = groups.count == 1
            ? String(localized: "Delete Group?")
            : String(localized: "Delete Empty Groups?")
        alert.informativeText = String(localized: "No tabs are left in: \(names).")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Keep")).keyEquivalent = "\u{1b}"

        alert.beginSheetModal(for: selected) { [weak selected] response in
            guard response == .alertFirstButtonReturn, let selected else { return }
            groups.forEach { delete($0, in: selected) }
        }
    }

    private static func delete(_ group: SidebarGroup, in window: NSWindow) {
        let all = controllers(in: window)
        for controller in all {
            controller.emptySidebarGroups.removeAll { $0 === group }
        }
        setNeedsRefresh()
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

    /// Called before a tab joins a group. With fewer than two tabs the group is
    /// shown expanded, so it must not collapse by itself when it gets another.
    static func willAddTab(to group: SidebarGroup, in window: NSWindow) {
        guard group.isCollapsed,
              controllers(in: window).filter({ $0.sidebarGroup === group }).count < 2 else { return }
        group.isCollapsed = false
        changed(group)
    }

    /// Saves and redraws after a change to a group.
    private static func changed(_ group: SidebarGroup) {
        for controller in TerminalController.all
        where controller.sidebarGroup === group || controller.emptySidebarGroups.contains(where: { $0 === group }) {
            controller.invalidateRestorableState()
        }
        setNeedsRefresh()
    }

    static func close(_ group: SidebarGroup, from controller: TerminalController) {
        guard let window = controller.window else { return }
        let all = controllers(in: window)
        let closing = all.filter { $0.sidebarGroup === group }
        guard !closing.isEmpty else {
            delete(group, in: window)
            return
        }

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
            closingGroup = group
            closing.reversed().forEach { $0.closeTabImmediately(registerRedo: false) }
            closingGroup = nil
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
