import Foundation

/// News from an agent in a terminal the user is not looking at.
///
/// The rules and timings are those of herdr's in-app toasts.
struct AgentNotification: Equatable {
    enum Kind: Equatable {
        case needsAttention, finished, failed

        /// What a change of the program status is worth telling, if anything.
        /// A program that becomes idle was stopped by the user, who knows.
        init?(from previous: Ghostty.ProgramStatus.State?, to next: Ghostty.ProgramStatus.State?) {
            guard previous != next else { return nil }
            switch next {
            case .blocked: self = .needsAttention
            case .done: self = .finished
            case .error: self = .failed
            case .idle, .working, nil: return nil
            }
        }

        var text: String {
            switch self {
            case .needsAttention: "needs attention"
            case .finished: "finished"
            case .failed: "failed"
            }
        }

        var duration: Duration {
            self == .finished ? .seconds(5) : .seconds(8)
        }
    }

    /// How long a status has to stay before it is told.
    static let delay: Duration = .seconds(1)

    let id = UUID()
    let surface: UUID
    let kind: Kind
    let title: String
    /// Where the agent is: its group and tab.
    let context: String
    /// The program's own words. Untrusted: show them, don't act on them.
    let message: String?
}

/// One notification is shown at a time, the rest wait in the order they came.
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
