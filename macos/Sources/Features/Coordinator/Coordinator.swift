import AppKit
import GhosttyKit

/// What the coordinator agent shows the user: its answer to an `@` ask and its
/// permission requests. The core runs the agent (`src/oy/coordinator.zig`).
@MainActor
final class Coordinator: ObservableObject {
    static let shared = Coordinator()

    struct Ask: Equatable {
        enum State: Equatable {
            case working
            case reply(String)
            case failed(String)
        }

        let id: UInt64
        let text: String
        var state: State
    }

    struct Permission: Identifiable, Equatable {
        struct Option: Equatable {
            let name: String
            let kind: String
        }

        let id: UInt64
        /// The tool the agent wants to call. Untrusted: show it, don't act on it.
        let title: String
        /// The tool's input, as JSON.
        let detail: String
        let options: [Option]
    }

    @Published private(set) var ask: Ask?
    @Published private(set) var permissions: [Permission] = []
    /// The tab whose window shows the coordinator.
    @Published private(set) var host: ObjectIdentifier?

    private var ghosttyApp: ghostty_app_t?

    private init() {}

    /// From the action callback. The C strings are only valid during it.
    nonisolated static func receive(_ app: ghostty_app_t, _ value: UnsafePointer<ghostty_action_oy_coordinator_s>) {
        let v = value.pointee
        let text = String(cString: v.text)
        let detail = String(cString: v.detail)
        let names = String(cString: v.options).split(separator: "\n", omittingEmptySubsequences: false)
        let kinds = String(cString: v.option_kinds).split(separator: "\n", omittingEmptySubsequences: false)
        let options = zip(names, kinds).map { Permission.Option(name: String($0), kind: String($1)) }
        let kind = v.kind
        let ask = v.ask
        let permission = v.permission

        DispatchQueue.main.async {
            let center = Coordinator.shared
            center.ghosttyApp = app
            switch kind {
            case GHOSTTY_OY_COORDINATOR_WORKING:
                center.ask = Ask(id: ask, text: text, state: .working)
            case GHOSTTY_OY_COORDINATOR_REPLY:
                center.update(ask, .reply(text))
            case GHOSTTY_OY_COORDINATOR_FAILED:
                center.update(ask, .failed(text))
            case GHOSTTY_OY_COORDINATOR_PERMISSION:
                center.permissions.append(
                    Permission(id: permission, title: text, detail: detail, options: options))
                if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
            default:
                return
            }
            center.chooseHost()
        }
    }

    private func update(_ id: UInt64, _ state: Ask.State) {
        guard ask?.id == id else { return }
        ask?.state = state
    }

    /// The window the user is in, or else the frontmost terminal window.
    private func chooseHost() {
        let controllers = NSApp.orderedWindows.compactMap { $0.windowController as? TerminalController }
        let key = controllers.first { $0.window?.isKeyWindow == true } ?? controllers.first
        host = key.map(ObjectIdentifier.init)
    }

    func answer(_ permission: Permission, option: Int?) {
        permissions.removeAll { $0.id == permission.id }
        guard let ghosttyApp else { return }
        ghostty_app_oy_coordinator_answer(ghosttyApp, permission.id, Int32(option ?? -1))
    }

    func dismissAsk() {
        ask = nil
    }
}
