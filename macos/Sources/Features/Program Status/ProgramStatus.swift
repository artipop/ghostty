import GhosttyKit
import SwiftUI

extension Ghostty {
    /// What the program running in a surface says it is doing (OSC 7501).
    struct ProgramStatus: Equatable {
        enum State {
            case idle, working, done, blocked, error
        }

        /// What a blocked program needs from the user.
        enum Kind {
            case permission, question, auth
        }

        let state: State
        let kind: Kind?
        /// A stable name of the program, such as `claude-code`.
        let app: String?
        /// One line of text from the program. Untrusted: show it, don't act on it.
        let message: String?

        /// Nil when the program has no status.
        init?(c: ghostty_action_program_status_s) {
            switch c.state {
            case GHOSTTY_PROGRAM_STATE_IDLE: state = .idle
            case GHOSTTY_PROGRAM_STATE_WORKING: state = .working
            case GHOSTTY_PROGRAM_STATE_DONE: state = .done
            case GHOSTTY_PROGRAM_STATE_BLOCKED: state = .blocked
            case GHOSTTY_PROGRAM_STATE_ERROR: state = .error
            default: return nil
            }

            switch c.kind {
            case GHOSTTY_PROGRAM_KIND_PERMISSION: kind = .permission
            case GHOSTTY_PROGRAM_KIND_QUESTION: kind = .question
            case GHOSTTY_PROGRAM_KIND_AUTH: kind = .auth
            default: kind = nil
            }

            app = String(cString: c.app).nonEmpty
            message = String(cString: c.msg).nonEmpty
        }

    }
}

/// The status indicator is a coloured dot. An idle program has none.
extension Ghostty.ProgramStatus.State {
    /// The higher, the more it needs the user. Same order as the records of one
    /// terminal in `program_status.zig`.
    var urgency: Int {
        switch self {
        case .idle: 0
        case .done: 1
        case .working: 2
        case .error: 3
        case .blocked: 4
        }
    }

    var color: Color? {
        switch self {
        case .idle: nil
        case .working: .yellow
        case .done: .blue
        case .blocked: .red
        case .error: .purple
        }
    }

    /// The dot as a character, for titles, where nothing can be drawn.
    var titleDot: String? {
        switch self {
        case .idle: nil
        case .working: "🟡"
        case .done: "🔵"
        case .blocked: "🔴"
        case .error: "🟣"
        }
    }

    var label: String? {
        switch self {
        case .idle: nil
        case .working: String(localized: "Working")
        case .done: String(localized: "Done")
        case .blocked: String(localized: "Waiting for you")
        case .error: String(localized: "Failed")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
