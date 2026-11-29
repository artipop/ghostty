import Foundation

/// A notification about an agent in a tab that is not on screen.
///
/// The rules and timings are those of herdr's in-app toasts.
struct AgentNotification: Equatable {
    enum Kind: Equatable {
        case needsAttention, finished, failed

        /// The notification for a change of the program status, if any. There
        /// is none for idle: that is a program the user stopped.
        init?(from previous: Ghostty.ProgramStatus.State?, to next: Ghostty.ProgramStatus.State?) {
            guard previous != next else { return nil }
            switch next {
            case .blocked: self = .needsAttention
            case .done: self = .finished
            case .error: self = .failed
            case .idle, .working, nil: return nil
            }
        }

        func title(app: String) -> String {
            switch self {
            case .needsAttention: String(localized: "\(app) needs attention")
            case .finished: String(localized: "\(app) finished")
            case .failed: String(localized: "\(app) failed")
            }
        }

        /// The state the notification is about, for its colour.
        var state: Ghostty.ProgramStatus.State {
            switch self {
            case .needsAttention: .blocked
            case .finished: .done
            case .failed: .error
            }
        }

        var duration: Duration {
            self == .finished ? .seconds(5) : .seconds(8)
        }
    }

    /// A status has to last this long to be notified about.
    static let delay: Duration = .seconds(1)

    let id = UUID()
    let surface: UUID
    let kind: Kind
    let title: String
    /// Where the agent is: its group and tab.
    let context: String
    /// The message of the program. Untrusted: show it, don't act on it.
    let message: String?
}

/// One notification is shown at a time, the others wait in order of arrival.
struct AgentNotificationQueue {
    static let maxWaiting = 8

    private(set) var current: AgentNotification?
    private(set) var waiting: [AgentNotification] = []

    /// A surface has at most one notification: its newest.
    mutating func push(_ notification: AgentNotification) {
        remove { $0 == notification.surface }
        guard current != nil else {
            current = notification
            return
        }

        if waiting.count == Self.maxWaiting { waiting.removeFirst() }
        waiting.append(notification)
    }

    /// Drops the current notification and shows the next one.
    mutating func advance() {
        current = waiting.isEmpty ? nil : waiting.removeFirst()
    }

    mutating func remove(where matches: (_ surface: UUID) -> Bool) {
        waiting.removeAll { matches($0.surface) }
        if let current, matches(current.surface) { advance() }
    }
}
