import Foundation
import Testing
@testable import Ghostty

struct SidebarLayoutTests {
    @Test func sectionsKeepFirstAppearanceOrder() {
        let sections = SidebarLayout.sections(["b1", "a1", "b2", "c1", "a2"], by: { $0.first! })

        #expect(sections.map(\.key) == ["b", "a", "c"])
        #expect(sections.map(\.items) == [["b1", "b2"], ["a1", "a2"], ["c1"]])
    }

    @Test(arguments: [
        (from: 2, to: 0, expected: 2),
        (from: 2, to: 9, expected: 3),
        (from: 3, to: 2, expected: 2),
        (from: 0, to: 1, expected: 1),
        (from: 4, to: 0, expected: 4),
    ])
    func moveStaysInsideGroup(from: Int, to: Int, expected: Int) {
        let keys = ["a", "a", "b", "b", "c"]
        #expect(SidebarLayout.clampMove(from: from, to: to, keys: keys) == expected)
    }

    struct Drop: Sendable {
        let item: String
        let key: String
        let next: String?
        let expected: [String]
    }

    @Test(arguments: [
        // Into another group, before a tab and at its end.
        Drop(item: "a1", key: "b", next: "b2", expected: ["a2", "b1", "a1", "b2", "c1"]),
        Drop(item: "a1", key: "b", next: nil, expected: ["a2", "b1", "b2", "a1", "c1"]),
        Drop(item: "c1", key: "a", next: "a1", expected: ["c1", "a1", "a2", "b1", "b2"]),
        // Inside its own group.
        Drop(item: "a2", key: "a", next: "a1", expected: ["a2", "a1", "b1", "b2", "c1"]),
        Drop(item: "a1", key: "a", next: nil, expected: ["a2", "a1", "b1", "b2", "c1"]),
        Drop(item: "a1", key: "a", next: "a1", expected: ["a1", "a2", "b1", "b2", "c1"]),
        // A new group goes to the end.
        Drop(item: "a1", key: "d", next: nil, expected: ["a2", "b1", "b2", "c1", "a1"]),
        // A group without tabs goes before the given tab.
        Drop(item: "a1", key: "d", next: "c1", expected: ["a2", "b1", "b2", "a1", "c1"]),
        // A tab of another group cannot split the target group.
        Drop(item: "a1", key: "b", next: "c1", expected: ["a2", "b1", "b2", "a1", "c1"]),
    ])
    func dropOrder(_ drop: Drop) {
        let items = ["a1", "a2", "b1", "b2", "c1"]
        let keys = items.map { String($0.prefix(1)) }

        #expect(SidebarLayout.order(items, keys: keys, moving: drop.item, to: drop.key, before: drop.next) == drop.expected)
    }

    @Test func emptyGroupsKeepTheirPositions() {
        let result = SidebarLayout.inserting(
            [(item: "z", position: 9), (item: "x", position: 0), (item: "y", position: 2)],
            into: ["a", "b"])

        #expect(result == ["x", "a", "y", "b", "z"])
    }

    @Test func collapsedStateIsSavedAndOptional() throws {
        let data = try JSONEncoder().encode(SidebarGroup(isCollapsed: true))
        #expect(try JSONDecoder().decode(SidebarGroup.self, from: data).isCollapsed)

        let old = Data(#"{"id":"6F2B3C1E-0000-4000-8000-000000000000","name":"work"}"#.utf8)
        #expect(try !JSONDecoder().decode(SidebarGroup.self, from: old).isCollapsed)
    }

    @Test func restoredTabsShareTheirGroup() throws {
        let data = try JSONEncoder().encode(SidebarGroup(name: "work"))
        let first = SidebarGroup.shared(try JSONDecoder().decode(SidebarGroup.self, from: data))
        let second = SidebarGroup.shared(try JSONDecoder().decode(SidebarGroup.self, from: data))

        #expect(first === second)
        #expect(first.name == "work")
    }
}
