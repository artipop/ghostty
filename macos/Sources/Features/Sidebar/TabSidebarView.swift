import AppKit
import Combine
import SwiftUI

/// What one window's sidebar shows. Each tab is a window with its own sidebar,
/// and each sidebar highlights its own tab.
final class TabSidebarModel: ObservableObject {
    struct Tab: Identifiable, Equatable {
        let id: ObjectIdentifier
        /// Weak so that a sidebar that is not on screen keeps no closed tab alive.
        private(set) weak var controller: TerminalController?
        let title: String
        let shortcut: String
        let color: NSColor?
        let isZoomed: Bool
        let isSelected: Bool
        /// The most urgent status among the splits of the tab.
        let status: Ghostty.ProgramStatus.State?

        static func == (lhs: Tab, rhs: Tab) -> Bool {
            lhs.id == rhs.id &&
            lhs.title == rhs.title &&
            lhs.shortcut == rhs.shortcut &&
            lhs.color == rhs.color &&
            lhs.isZoomed == rhs.isZoomed &&
            lhs.isSelected == rhs.isSelected &&
            lhs.status == rhs.status
        }

        init(_ controller: TerminalController, isSelected: Bool) {
            let window = controller.window as? TerminalWindow
            self.id = ObjectIdentifier(controller)
            self.controller = controller
            self.title = controller.window?.title ?? ""
            self.shortcut = window?.keyEquivalent ?? ""
            self.color = window?.tabColor.displayColor
            self.isZoomed = controller.surfaceTree.isZoomed
            self.isSelected = isSelected
            self.status = controller.surfaceTree
                .compactMap(\.programStatus?.state)
                .max { $0.urgency < $1.urgency }
        }
    }

    struct Group: Identifiable, Equatable {
        let id: UUID
        let group: SidebarGroup
        let name: String
        let isCollapsed: Bool
        let tabs: [Tab]

        var canCollapse: Bool { tabs.count > 1 }

        var visibleTabs: [Tab] {
            isCollapsed ? tabs.filter(\.isSelected) : tabs
        }

        /// The most urgent status among the tabs that have no row.
        var hiddenStatus: Ghostty.ProgramStatus.State? {
            guard isCollapsed else { return nil }
            return tabs.filter { !$0.isSelected }
                .compactMap(\.status)
                .max { $0.urgency < $1.urgency }
        }

        static func == (lhs: Group, rhs: Group) -> Bool {
            lhs.id == rhs.id &&
            lhs.name == rhs.name &&
            lhs.isCollapsed == rhs.isCollapsed &&
            lhs.tabs == rhs.tabs
        }
    }

    @Published private(set) var groups: [Group] = []
    @Published private(set) var isVisible: Bool
    @Published var width: CGFloat

    private(set) weak var controller: TerminalController?
    private var cancellables: Set<AnyCancellable> = []

    init(_ controller: TerminalController) {
        self.controller = controller
        self.isVisible = TabSidebar.isVisible(in: controller.window)
        self.width = TabSidebar.width

        NotificationCenter.default.publisher(for: TabSidebar.needsRefresh)
            .sink { [weak self] _ in self?.reloadIfSelected() }
            .store(in: &cancellables)

        // Without waiting, so a tab never appears with what it showed last time.
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: controller.window)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)

        TabSidebar.setNeedsRefresh()
    }

    private func reloadIfSelected() {
        guard let window = controller?.window else { return }
        guard window.tabGroup?.selectedWindow ?? window === window else { return }
        reload()
    }

    private func reload() {
        guard let controller, let window = controller.window else { return }

        let visible = TabSidebar.isVisible(in: window)
        if isVisible != visible { isVisible = visible }
        if width != TabSidebar.width { width = TabSidebar.width }

        let groups = TabSidebar.layout(in: window).map { group, tabs in
            Group(
                id: group.id,
                group: group,
                name: group.name
                    ?? tabs.first.map(Self.defaultName(of:))
                    ?? group.emptyName
                    ?? String(localized: "Group"),
                // A group left with one tab shows it, whatever was saved.
                isCollapsed: group.isCollapsed && tabs.count > 1,
                tabs: tabs.map { Tab($0, isSelected: $0 === controller) })
        }

        if self.groups != groups { self.groups = groups }
    }

    static func defaultName(of controller: TerminalController) -> String {
        let surface = controller.focusedSurface ?? controller.surfaceTree.root?.leftmostLeaf()
        guard let pwd = surface?.pwd, !pwd.isEmpty else { return String(localized: "Group") }
        if pwd == NSHomeDirectory() { return "~" }
        return URL(fileURLWithPath: pwd).lastPathComponent
    }
}

/// Puts the sidebar to the left of the terminal.
struct TabSidebarContainer<Content: View>: View {
    @ObservedObject var ghostty: Ghostty.App
    @StateObject private var model: TabSidebarModel
    private let content: Content

    init(ghostty: Ghostty.App, controller: TerminalController, @ViewBuilder content: () -> Content) {
        self.ghostty = ghostty
        self._model = StateObject(wrappedValue: TabSidebarModel(controller))
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.isVisible {
                TabSidebarView(model: model)
                    // The terminal alone decides the ideal height of the window.
                    .frame(width: model.width)
                    .frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity)
                    .background(ghostty.config.backgroundColor.opacity(ghostty.config.backgroundOpacity))

                TabSidebarDivider(model: model)
            }

            content
        }
    }
}

private struct TabSidebarDivider: View {
    @ObservedObject var model: TabSidebarModel
    @State private var startWidth: CGFloat?

    var body: some View {
        Color(NSColor.separatorColor)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .backport.pointerStyle(.resizeLeftRight)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startWidth ?? model.width
                                startWidth = start
                                TabSidebar.width = start + value.translation.width
                                model.width = TabSidebar.width
                            }
                            .onEnded { _ in startWidth = nil }
                    )
            )
            .zIndex(1)
    }
}

private struct TabSidebarView: View {
    @ObservedObject var model: TabSidebarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.groups) { group in
                            TabSidebarGroupView(model: model, group: group)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.groups) { groups in
                    let selected = groups.flatMap(\.tabs).first(where: \.isSelected)
                    if let selected { proxy.scrollTo(selected.id) }
                }
            }

            Divider()

            Button {
                if let controller = model.controller { TabSidebar.newGroup(from: controller) }
            } label: {
                Label("New Group", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .help("New Group (⌃⌘N)")
        }
        .background(Color.primary.opacity(0.04))
    }
}

private struct TabSidebarGroupView: View {
    let model: TabSidebarModel
    let group: TabSidebarModel.Group
    @State private var isHovered = false
    @State private var dropPosition: TabSidebarDropPosition?

    private static let headerHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(group.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                if let status = group.hiddenStatus, let color = status.color {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                        .help(status.label ?? "")
                        .accessibilityLabel(status.label ?? "")
                }

                Spacer(minLength: 0)

                // On the right, as in macOS sidebars, so that the group name
                // starts left of the tab titles. A collapsed group always shows it.
                if group.canCollapse {
                    Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 14)
                        .opacity(group.isCollapsed || isHovered ? 1 : 0)
                }

                Button(action: newTab) {
                    Image(systemName: "plus")
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .opacity(isHovered ? 1 : 0)
                .help("New Tab in Group")
            }
            .padding(.leading, 6)
            .frame(height: Self.headerHeight)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.accentColor.opacity(dropPosition == nil ? 0 : 0.25))
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: click)
            .onDrop(of: [.ghosttySidebarTab], delegate: TabSidebarDropDelegate(
                target: model.controller,
                height: Self.headerHeight,
                position: $dropPosition,
                perform: { controller, _ in
                    TabSidebar.move(controller, to: group.group, before: nil)
                }))
            .contextMenu {
                if group.canCollapse {
                    Button(group.isCollapsed ? "Expand Group" : "Collapse Group", action: toggle)
                }
                Button("New Tab", action: newTab)
                Button("Rename Group…", action: rename)
                Divider()
                Button(group.tabs.isEmpty ? "Delete Group" : "Close Group") {
                    if let controller = model.controller { TabSidebar.close(group.group, from: controller) }
                }
            }

            ForEach(group.visibleTabs) { tab in
                TabSidebarRow(
                    model: model,
                    group: group,
                    tab: tab,
                    otherGroups: model.groups.filter { $0.id != group.id })
                    .id(tab.id)
            }
        }
    }

    private func toggle() {
        guard group.canCollapse else { return }
        TabSidebar.toggleCollapsed(group.group)
    }

    /// A click collapses or expands without waiting for a possible second click.
    /// The second click of a double click takes that back and renames.
    private func click() {
        toggle()
        if NSApp.currentEvent?.clickCount == 2 { rename() }
    }

    private func newTab() {
        if let controller = model.controller { TabSidebar.newTab(in: group.group, from: controller) }
    }

    private func rename() {
        guard let window = model.controller?.window else { return }
        TabSidebar.rename(group.group, current: group.name, in: window)
    }
}

private struct TabSidebarRow: View {
    let model: TabSidebarModel
    let group: TabSidebarModel.Group
    let tab: TabSidebarModel.Tab
    let otherGroups: [TabSidebarModel.Group]
    @State private var isHovered = false
    @State private var dropPosition: TabSidebarDropPosition?

    private static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 6) {
            if let status = tab.status, let color = status.color {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .help(status.label ?? "")
                    .accessibilityLabel(status.label ?? "")
            }

            if let color = tab.color {
                Circle()
                    .fill(Color(color))
                    .frame(width: 6, height: 6)
            }

            Text(tab.title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if tab.isZoomed {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9))
                    .foregroundColor(.accentColor)
                    .help("A split is zoomed")
            }

            // The close button takes the place of the shortcut under the pointer.
            ZStack(alignment: .trailing) {
                Text(tab.shortcut)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .opacity(isHovered ? 0 : 1)

                Button {
                    if let controller = tab.controller { TabSidebar.close(controller) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1 : 0)
                .help("Close Tab")
            }
            .frame(minWidth: 16, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: Self.height)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.primary.opacity(tab.isSelected ? 0.14 : (isHovered ? 0.07 : 0)))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            if let controller = tab.controller { TabSidebar.select(controller) }
        }
        .contextMenu {
            Button("Rename Tab…") {
                if let controller = tab.controller { TabSidebar.renameTab(controller) }
            }
            Menu("Move to Group") {
                ForEach(otherGroups) { other in
                    Button(other.name) {
                        if let controller = tab.controller { TabSidebar.move(controller, to: other.group) }
                    }
                }
                if !otherGroups.isEmpty { Divider() }
                Button("New Group") {
                    if let controller = tab.controller { TabSidebar.move(controller, to: SidebarGroup()) }
                }
            }
            Divider()
            Button("Close Tab") {
                if let controller = tab.controller { TabSidebar.close(controller) }
            }
        }
        .overlay(alignment: dropPosition == .after ? .bottom : .top) {
            if dropPosition != nil {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .onDrag { TabSidebarDrag.begin(tab.controller) }
        .onDrop(of: [.ghosttySidebarTab], delegate: TabSidebarDropDelegate(
            target: model.controller,
            height: Self.height,
            position: $dropPosition,
            perform: drop))
        .help(tab.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(tab.isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func drop(_ dragged: TerminalController, _ position: TabSidebarDropPosition) {
        guard let controller = tab.controller, dragged !== controller else { return }

        var next: TerminalController? = controller
        if position == .after {
            // The tab that follows in the group, hidden ones included.
            let rest = group.tabs.drop { $0.id != tab.id }.dropFirst()
            next = rest.compactMap(\.controller).first { $0 !== dragged }
        }

        TabSidebar.move(dragged, to: group.group, before: next)
    }
}
