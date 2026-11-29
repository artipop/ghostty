import SwiftUI

/// The notification card in the bottom right corner of a tab. Every tab has one;
/// only the tab that hosts the notification shows it.
struct AgentNotificationOverlay: View {
    weak var controller: TerminalController?
    @ObservedObject private var center = AgentNotificationCenter.shared

    var body: some View {
        if let notification = center.current,
           let controller,
           center.host == ObjectIdentifier(controller) {
            AgentNotificationCard(
                notification: notification,
                open: { center.open(notification) },
                dismiss: { center.dismiss(notification) })
            .padding(16)
        }
    }
}

private struct AgentNotificationCard: View {
    let notification: AgentNotification
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle()
                        .fill(notification.kind == .finished ? Color.blue : Color.red)
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: notification.title).fontWeight(.semibold)
                        Text(verbatim: notification.context).foregroundColor(.secondary)
                        if let message = notification.message {
                            Text(verbatim: message).foregroundColor(.secondary)
                        }
                    }
                    .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the terminal")

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .foregroundColor(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(10)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(NSColor.separatorColor)))
        .shadow(radius: 8, y: 2)
    }
}
