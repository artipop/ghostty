import Foundation
import Testing
@testable import Ghostty

struct AgentNotificationTests {
    typealias State = Ghostty.ProgramStatus.State
    typealias Kind = AgentNotification.Kind

    @Test(arguments: [
        (from: State.working, to: State.blocked, kind: Kind.needsAttention),
        (from: State.working, to: State.done, kind: Kind.finished),
        (from: State.blocked, to: State.error, kind: Kind.failed),
    ])
    func changeWorthTelling(from: Ghostty.ProgramStatus.State, to: Ghostty.ProgramStatus.State, kind: AgentNotification.Kind) {
        #expect(Kind(from: from, to: to) == kind)
    }

    @Test func nothingToTell() {
        #expect(Kind(from: nil, to: .idle) == nil)
        #expect(Kind(from: .idle, to: .working) == nil)
        // Stopped by the user.
        #expect(Kind(from: .blocked, to: .idle) == nil)
        #expect(Kind(from: .blocked, to: .blocked) == nil)
        #expect(Kind(from: .done, to: nil) == nil)
    }

    private func notification(_ surface: UUID, title: String = "") -> AgentNotification {
        .init(surface: surface, kind: .finished, title: title, context: "", message: nil)
    }

    @Test func queueShowsOneAndKeepsTheRestInOrder() {
        var queue = AgentNotificationQueue()
        let surfaces = [UUID(), UUID(), UUID()]
        surfaces.forEach { queue.push(notification($0)) }

        #expect(queue.current?.surface == surfaces[0])
        queue.advance()
        #expect(queue.current?.surface == surfaces[1])
        queue.remove { $0 == surfaces[1] }
        #expect(queue.current?.surface == surfaces[2])
        queue.advance()
        #expect(queue.current == nil)
    }

    @Test func surfaceKeepsOnlyItsNewest() {
        var queue = AgentNotificationQueue()
        let first = UUID()
        let second = UUID()
        queue.push(notification(first, title: "old"))
        queue.push(notification(second))
        queue.push(notification(first, title: "new"))

        #expect(queue.current?.surface == second)
        #expect(queue.waiting.map(\.title) == ["new"])
    }

    @Test func oldestWaitingIsDroppedWhenFull() {
        var queue = AgentNotificationQueue()
        let surfaces = (0..<AgentNotificationQueue.maxWaiting + 2).map { _ in UUID() }
        surfaces.forEach { queue.push(notification($0)) }

        #expect(queue.current?.surface == surfaces[0])
        #expect(queue.waiting.map(\.surface) == Array(surfaces.dropFirst(2)))
    }
}
