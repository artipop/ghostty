import SwiftUI

/// The coordinator's answer and permission requests, in the top right corner of
/// the window the user is in.
struct CoordinatorOverlay: View {
    weak var controller: TerminalController?
    @ObservedObject private var coordinator = Coordinator.shared

    var body: some View {
        if let controller, coordinator.host == ObjectIdentifier(controller),
           coordinator.ask != nil || !coordinator.permissions.isEmpty {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(coordinator.permissions) { permission in
                    CoordinatorPermissionCard(permission: permission) { option in
                        coordinator.answer(permission, option: option)
                    }
                }
                if let ask = coordinator.ask {
                    CoordinatorAskCard(ask: ask) { coordinator.dismissAsk() }
                }
            }
            .padding(16)
        }
    }
}

private struct CoordinatorAskCard: View {
    let ask: Coordinator.Ask
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "@ " + ask.text)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                switch ask.state {
                case .working:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").foregroundColor(.secondary)
                    }
                case .reply(let reply):
                    Text(verbatim: reply.isEmpty ? String(localized: "Done.") : reply)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .failed(let message):
                    Text(verbatim: message)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark").foregroundColor(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .coordinatorCard()
    }
}

private struct CoordinatorPermissionCard: View {
    let permission: Coordinator.Permission
    let answer: (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The coordinator wants to use \(Self.toolName(permission.title))")
                .fontWeight(.semibold)
            if !permission.detail.isEmpty, permission.detail != "{}" {
                ScrollView {
                    Text(verbatim: permission.detail)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
            HStack {
                Spacer(minLength: 0)
                ForEach(Array(permission.options.enumerated()), id: \.offset) { index, option in
                    Button(Self.label(option)) { answer(index) }
                        .help(option.name)
                        .keyboardShortcut(option.kind == "allow_once" ? .defaultAction : nil)
                }
            }
        }
        .coordinatorCard()
    }

    /// `mcp__oy__split` reads as `oy: split`; other titles stay as they are.
    static func toolName(_ title: String) -> String {
        let parts = title.components(separatedBy: "__")
        guard parts.count == 3, parts[0] == "mcp" else { return title }
        return "\(parts[1]): \(parts[2])"
    }

    static func label(_ option: Coordinator.Permission.Option) -> String {
        switch option.kind {
        case "allow_once": String(localized: "Allow")
        case "allow_always": String(localized: "Always Allow")
        case "reject_once": String(localized: "Deny")
        case "reject_always": String(localized: "Always Deny")
        default: option.name
        }
    }
}

private extension View {
    func coordinatorCard() -> some View {
        self
            .padding(10)
            .frame(width: 360)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
            .shadow(radius: 8, y: 2)
    }
}
