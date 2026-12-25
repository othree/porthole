import SwiftUI

// Groups of windows, and which window is in which.
extension SettingsModel {
    var groups: [WindowGroup] { store.groups }

    /// The group the window is in, if it still exists.
    func groupID(of id: UUID) -> UUID? {
        configs[id].flatMap { store.group(of: $0)?.id }
    }

    @discardableResult
    func addGroup() -> UUID {
        objectWillChange.send()
        let names = Set(store.groups.map(\.name))
        let number = ((store.groups.count + 1)...).first { !names.contains(L("群組 %@", $0)) } ?? 1
        let group = WindowGroup(name: L("群組 %@", number))
        store.groups.append(group)
        groupsChanged()
        return group.id
    }

    /// Picked in a window's group menu: makes a group and puts the window in it.
    static let newGroupTag = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    /// Removes the group; its windows are then in none.
    func removeGroup(_ id: UUID) {
        objectWillChange.send()
        store.groups.removeAll { $0.id == id }
        for config in store.windows where config.group == id {
            updateWindow(config.id) { $0.group = nil }
        }
        refreshConfigs()
        groupsChanged()
    }

    func groupBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<WindowGroup, Value>) -> Binding<Value> {
        Binding(
            get: { [self] in (store.groups.first { $0.id == id } ?? WindowGroup(id: id, name: ""))[keyPath: keyPath] },
            set: { [self] value in
                objectWillChange.send()
                guard let index = store.groups.firstIndex(where: { $0.id == id }) else { return }
                store.groups[index][keyPath: keyPath] = value
                // A name changes nothing about who plays or is heard.
                if keyPath != \WindowGroup.name { groupsChanged() }
            }
        )
    }

    /// Puts a saved window in a group, or in none. Returns whether it moved.
    func move(_ id: UUID, to group: UUID?) -> Bool {
        guard configs[id] != nil else {
            message = L("先按「儲存並連線」，才能把新視窗放進群組")
            return false
        }
        guard groupID(of: id) != group else { return false }
        windowGroupBinding(id).wrappedValue = group
        return true
    }

    /// The window's group, for the picker on its Display page.
    func windowGroupBinding(_ id: UUID) -> Binding<UUID?> {
        Binding(
            get: { [self] in groupID(of: id) },
            set: { [self] value in
                let value = value == Self.newGroupTag ? addGroup() : value
                updateWindow(id) { $0.group = value }
                refreshConfigs()
                groupsChanged()
            }
        )
    }
}
