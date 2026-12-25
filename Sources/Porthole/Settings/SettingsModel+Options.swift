import AppKit
import StreamSource
import SwiftUI

// Options that take effect at once, and what a page needs to know to show them.
extension SettingsModel {
    /// A symbol for what a window shows, for the sidebar.
    func symbol(for item: Item) -> String {
        switch StreamPlan.parse(item.url) {
        case .single(.rtsp): "video"
        case .single(.youtube): "play.rectangle"
        case .single(.web): "globe"
        case .single(.image): "photo"
        case .channel: "dot.radiowaves.left.and.right"
        case .file(let url) where StreamPlan.isFolder(url): "photo.on.rectangle"
        case .list, .file: "list.bullet.rectangle"
        case .single: "rectangle.dashed"
        }
    }

    /// Whether the window's address has a picture from the web, which the refresh setting is for.
    func showsWebImage(_ id: UUID) -> Bool {
        func web(_ source: StreamSource) -> Bool {
            switch source {
            case .image(let url): !url.isFileURL
            // An address without a picture's file type that turned out to be one.
            case .web(let url): ImageCache.has(url)
            default: false
            }
        }
        switch StreamPlan.parse(store.url(for: id)) {
        case .single(let source): return web(source)
        case .list(let entries): return entries.contains { web($0.source) }
        case .file(let url): return !StreamPlan.isFolder(url)
        case .channel: return false
        }
    }

    /// Whether the window can go through several pictures: a folder, or a list with pictures in it.
    func showsSlideshow(_ id: UUID) -> Bool {
        switch StreamPlan.parse(store.url(for: id)) {
        // A list file may hold pictures too.
        case .file: return true
        case .list(let entries): return entries.contains { if case .image = $0.source { true } else { false } }
        case .single, .channel: return false
        }
    }

    func refreshConfigs() {
        configs = Dictionary(uniqueKeysWithValues: store.windows.map { ($0.id, $0) })
    }

    func binding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<WindowConfig, Value>) -> Binding<Value> {
        Binding(
            get: { [self] in (configs[id] ?? WindowConfig(id: id, name: ""))[keyPath: keyPath] },
            set: { [self] value in
                updateWindow(id) { $0[keyPath: keyPath] = value }
                refreshConfigs()
            }
        )
    }

    /// For a switch that reads the opposite way round from what is stored.
    func binding(_ id: UUID, _ keyPath: WritableKeyPath<WindowConfig, Bool>, inverted: Bool) -> Binding<Bool> {
        let plain = binding(id, keyPath)
        return Binding(get: { plain.wrappedValue != inverted }, set: { plain.wrappedValue = $0 != inverted })
    }

    func generalBinding(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Bool>, then: (() -> Void)? = nil) -> Binding<Bool> {
        Binding(
            get: { [self] in store[keyPath: keyPath] },
            set: { [self] value in
                objectWillChange.send()
                store[keyPath: keyPath] = value
                then?()
            }
        )
    }
}
