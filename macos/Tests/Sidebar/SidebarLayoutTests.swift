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

    @Test func restoredTabsShareTheirGroup() throws {
        let data = try JSONEncoder().encode(SidebarGroup(name: "work"))
        let first = SidebarGroup.shared(try JSONDecoder().decode(SidebarGroup.self, from: data))
        let second = SidebarGroup.shared(try JSONDecoder().decode(SidebarGroup.self, from: data))

        #expect(first === second)
        #expect(first.name == "work")
    }
}
