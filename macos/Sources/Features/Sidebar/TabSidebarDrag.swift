import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A tab dragged inside the tab sidebar.
    static let ghosttySidebarTab = UTType(exportedAs: "org.deffun.oy.sidebarTab")
}

/// The tab being dragged in a sidebar. A drag never leaves the app, so the
/// pasteboard only says what kind of thing is dragged.
enum TabSidebarDrag {
    private(set) static weak var controller: TerminalController?

    static func begin(_ controller: TerminalController?) -> NSItemProvider {
        self.controller = controller

        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.ghosttySidebarTab.identifier,
            visibility: .ownProcess
        ) { completion in
            completion(Data(), nil)
            return nil
        }
        return provider
    }

    /// The dragged tab, if it is a tab of the same window as `target`.
    static func tab(for target: TerminalController?) -> TerminalController? {
        guard let controller, let window = controller.window,
              let target = target?.window,
              TabSidebar.controllers(in: target).contains(where: { $0.window === window }) else { return nil }
        return controller
    }
}

/// Where a dragged tab lands relative to the view under the pointer.
enum TabSidebarDropPosition {
    case before, after
}

/// A drop target that tracks whether the pointer is in its upper or lower half.
struct TabSidebarDropDelegate: DropDelegate {
    let target: TerminalController?
    let height: CGFloat
    @Binding var position: TabSidebarDropPosition?
    let perform: (TerminalController, TabSidebarDropPosition) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.ghosttySidebarTab]) && TabSidebarDrag.tab(for: target) != nil
    }

    func dropEntered(info: DropInfo) {
        position = position(of: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        position = position(of: info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        position = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        position = nil
        guard let controller = TabSidebarDrag.tab(for: target) else { return false }
        perform(controller, position(of: info))
        return true
    }

    private func position(of info: DropInfo) -> TabSidebarDropPosition {
        info.location.y < height / 2 ? .before : .after
    }
}
