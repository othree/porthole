import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A window dragged within the settings' sidebar, to put it in another group.
enum WindowRef {
    static let type = UTType(exportedAs: "local.porthole.window-ref", conformingTo: .data)

    static func provider(_ id: UUID) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(id.uuidString.utf8), nil)
            return nil
        }
        return provider
    }
}

/// Links, pictures, folders and list files dropped on the sidebar, each becoming a new window.
/// A window dragged within the sidebar is not one of them: between rows it is not taken at all.
struct AddDrop: DropDelegate {
    let model: SettingsModel
    private static let types: [UTType] = [.fileURL, .url]

    func validateDrop(info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [WindowRef.type]) && info.hasItemsConforming(to: Self.types)
    }

    func dropEntered(info: DropInfo) { model.dropTargeted = true }
    func dropExited(info: DropInfo) { model.dropTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        model.dropTargeted = false
        let providers = info.itemProviders(for: Self.types)
        guard !providers.isEmpty else { return false }
        let found = Found()
        let loading = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            loading.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                if let url = object as? URL { found.add(url, at: index) }
                loading.leave()
            }
        }
        loading.notify(queue: .main) { [model] in
            _ = model.addDropped(found.urls)
        }
        return true
    }

    /// The addresses loaded so far, kept in the order they were dropped in.
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var byIndex: [Int: URL] = [:]
        func add(_ url: URL, at index: Int) { lock.withLock { byIndex[index] = url } }
        var urls: [URL] { lock.withLock { byIndex.sorted { $0.key < $1.key }.map(\.value) } }
    }
}

/// Where a dragged window lands in the sidebar: its group, or none. Dropping it where it already
/// is does nothing, and the pointer says so rather than offering to add.
struct GroupDrop: DropDelegate {
    let group: UUID?
    /// The row the drop is on, `SettingsModel.headerRow` for the group's title, or nil for an empty group's placeholder.
    let row: UUID?
    let model: SettingsModel

    var moves: Bool {
        guard let id = model.dragging else { return false }
        return model.groupID(of: id) != group
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [WindowRef.type])
    }

    func dropEntered(info: DropInfo) {
        // The drag has started, so its picture of the row is taken: the row can lose its box now.
        model.dragLifted = nil
        model.dropTarget = moves ? SettingsModel.DropTarget(group: group, row: row) : nil
    }

    /// Only the row that set the highlight clears it: moving to the next row of the same
    /// group may tell that row it was entered before telling this one it was left.
    func dropExited(info: DropInfo) {
        if model.dropTarget?.row == row, model.dropTarget?.group == group { model.dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.dragLifted != nil { model.dragLifted = nil }
        return DropProposal(operation: moves ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            model.dragging = nil
            model.dropTarget = nil
        }
        guard moves, let id = model.dragging else { return false }
        return model.move(id, to: group)
    }
}
