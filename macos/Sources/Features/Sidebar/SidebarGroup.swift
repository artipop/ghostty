import Foundation

/// A named set of tabs shown together in the tab sidebar.
///
/// Every tab refers to its group. Tabs of one group are kept next to each other
/// in the native tab group, so the sidebar order is the tab order.
final class SidebarGroup: Codable {
    let id: UUID

    /// The name the user gave. When nil the sidebar names the group after the
    /// working directory of its first tab.
    var name: String?

    /// A collapsed group hides its rows, except the selected tab.
    var isCollapsed: Bool

    init(id: UUID = UUID(), name: String? = nil, isCollapsed: Bool = false) {
        self.id = id
        self.name = name
        self.isCollapsed = isCollapsed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)

        // State saved by an earlier version has no such key.
        isCollapsed = try container.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
    }

    /// Restored groups by id, held weakly.
    private static let restored = NSMapTable<NSUUID, SidebarGroup>.strongToWeakObjects()

    /// Every restored tab decodes its own copy of the group. This returns the one
    /// object that all tabs of that group must share.
    static func shared(_ decoded: SidebarGroup) -> SidebarGroup {
        if let existing = restored.object(forKey: decoded.id as NSUUID) {
            return existing
        }

        restored.setObject(decoded, forKey: decoded.id as NSUUID)
        return decoded
    }
}

/// The ordering rules of the sidebar, independent of windows.
enum SidebarLayout {
    struct Section<Key: Hashable, Item> {
        let key: Key
        var items: [Item]
    }

    /// Groups items by key. Sections are in order of first appearance and items
    /// keep their relative order.
    static func sections<Key: Hashable, Item>(
        _ items: [Item],
        by key: (Item) -> Key
    ) -> [Section<Key, Item>] {
        var result: [Section<Key, Item>] = []
        var indexes: [Key: Int] = [:]
        for item in items {
            let itemKey = key(item)
            if let index = indexes[itemKey] {
                result[index].items.append(item)
            } else {
                indexes[itemKey] = result.count
                result.append(.init(key: itemKey, items: [item]))
            }
        }

        return result
    }

    /// The tab order after `item` is dropped into the group `key`: before `next`,
    /// or at the end of the group when `next` is nil. A group without other tabs
    /// goes to the end. `keys` are the groups of `items`, in the same order.
    static func order<Item: Equatable, Key: Equatable>(
        _ items: [Item],
        keys: [Key],
        moving item: Item,
        to key: Key,
        before next: Item?
    ) -> [Item] {
        guard items.contains(item), next != item else { return items }

        let others = zip(items, keys).filter { $0.0 != item }
        let index = next.flatMap { next in others.firstIndex { $0.0 == next && $0.1 == key } }
            ?? others.lastIndex { $0.1 == key }.map { $0 + 1 }
            ?? others.count

        var result = others.map(\.0)
        result.insert(item, at: index)
        return result
    }

    /// Limits a tab move from `source` to `destination` to the run of tabs that
    /// share the key of the source, so that a move never splits a group.
    static func clampMove<Key: Equatable>(from source: Int, to destination: Int, keys: [Key]) -> Int {
        guard keys.indices.contains(source) else { return destination }

        var lower = source
        while lower > 0, keys[lower - 1] == keys[source] { lower -= 1 }

        var upper = source
        while upper < keys.count - 1, keys[upper + 1] == keys[source] { upper += 1 }

        return min(max(destination, lower), upper)
    }
}
