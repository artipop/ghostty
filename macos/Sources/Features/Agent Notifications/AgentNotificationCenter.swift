import AppKit
import Combine

/// Turns status changes of all terminals into notifications.
///
/// The card is shown in the window the user is in, never about the tab on screen
/// there. While the app is not in front the user is away from every tab, which
/// adds a system banner and the bell mark. `agent-notifications` turns each of
/// these on and off.
@MainActor
final class AgentNotificationCenter: ObservableObject {
    static let shared = AgentNotificationCenter()

    @Published private(set) var current: AgentNotification?
    /// The tab whose window shows the notification.
    @Published private(set) var host: ObjectIdentifier?

    private var queue = AgentNotificationQueue() {
        didSet { queueDidChange() }
    }

    /// The last state of each surface that reports one.
    private var states: [UUID: Ghostty.ProgramStatus.State] = [:]
    private var pending: [UUID: Task<Void, Never>] = [:]
    private var expiry: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // Viewing a tab removes its notifications. Both events are handled on
        // the next turn of the main queue, when the windows have settled.
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let window = notification.object as? NSWindow,
                      let controller = window.windowController as? TerminalController else { return }
                self?.didView(controller)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.dropClosed() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.userReturned() }
            .store(in: &cancellables)
    }

    /// Call after the program status of a surface was set.
    func statusDidChange(_ view: Ghostty.SurfaceView) {
        let surface = view.id
        let previous = states[surface]
        let next = view.programStatus?.state
        guard previous != next else { return }
        states[surface] = next

        // A pending or shown notification of this surface is out of date.
        pending.removeValue(forKey: surface)?.cancel()
        queue.remove { $0 == surface }

        guard let kind = AgentNotification.Kind(from: previous, to: next) else { return }
        pending[surface] = Task { [weak self, weak view] in
            guard (try? await Task.sleep(for: AgentNotification.delay)) != nil,
                  let view else { return }
            self?.deliver(kind, from: view)
        }
    }

    /// Shows the tab and the split of the agent.
    func open(_ notification: AgentNotification) {
        queue.remove { $0 == notification.surface }
        guard let (_, view) = find(notification.surface) else { return }

        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: Ghostty.Notification.ghosttyPresentTerminal, object: view)
    }

    func dismiss(_ notification: AgentNotification) {
        queue.remove { $0 == notification.surface }
    }

    private var features: Ghostty.Config.AgentNotificationFeatures {
        (NSApp.delegate as? AppDelegate)?.ghostty.config.agentNotifications ?? .defaultValue
    }

    private func deliver(_ kind: AgentNotification.Kind, from view: Ghostty.SurfaceView) {
        pending[view.id] = nil

        // Quick terminals have no tab to open, so they get no notification.
        guard let status = view.programStatus,
              let (controller, _) = find(view.id) else { return }

        let features = self.features
        let onScreen = controller === hostController()
        let away = !NSApp.isActive

        // As in herdr, a program that waits for the user is heard even when its
        // tab is on screen.
        if features.contains(.sound), kind == .needsAttention || away || !onScreen {
            NSSound(named: kind == .finished ? "Glass" : "Ping")?.play()
        }

        if onScreen && !away { return }

        let title = kind.title(app: status.app ?? String(localized: "Program"))
        let group = controller.sidebarGroup.name ?? TabSidebarModel.defaultName(of: controller)

        if away {
            if features.contains(.bell) {
                view.markBell()
                NSApp.requestUserAttention(.informationalRequest)
            }

            if features.contains(.banner) {
                // The sound is ours, so that it has its own switch.
                Ghostty.App.showDesktopNotification(
                    view,
                    title: title,
                    body: status.message ?? "",
                    requireFocus: false,
                    sound: false)
            }
        }

        // The tab on screen needs no card: it is what the user returns to.
        guard features.contains(.card), !onScreen else { return }
        queue.push(AgentNotification(
            surface: view.id,
            kind: kind,
            title: title,
            context: view.title.isEmpty ? group : "\(group) · \(view.title)",
            message: status.message))
    }

    private func queueDidChange() {
        let next = queue.current
        guard next?.id != current?.id else { return }

        current = next
        host = next == nil ? nil : hostController().map(ObjectIdentifier.init)
        startExpiry()
    }

    private func startExpiry() {
        expiry?.cancel()
        expiry = nil

        // With `wait` a card doesn't run out while there is nobody to see it.
        guard let current, NSApp.isActive || !features.contains(.wait) else { return }
        expiry = Task { [weak self] in
            guard (try? await Task.sleep(for: current.kind.duration)) != nil else { return }
            self?.queue.advance()
        }
    }

    private func userReturned() {
        if expiry == nil { startExpiry() }
    }

    private func didView(_ controller: TerminalController) {
        let seen = Set(controller.surfaceTree.map(\.id))
        queue.remove { seen.contains($0) }
        if current != nil { host = ObjectIdentifier(controller) }
    }

    private func dropClosed() {
        queue.remove { find($0) == nil }
        if current != nil { host = hostController().map(ObjectIdentifier.init) }
    }

    /// The selected tab of the window the user is or was last in.
    private func hostController() -> TerminalController? {
        let parent = TerminalController.preferredParent
        return parent?.window?.tabGroup?.selectedWindow?.windowController as? TerminalController ?? parent
    }

    private func find(_ surface: UUID) -> (TerminalController, Ghostty.SurfaceView)? {
        for controller in TerminalController.all {
            if let view = controller.surfaceTree.first(where: { $0.id == surface }) {
                return (controller, view)
            }
        }

        return nil
    }
}
