import Foundation
import StreamSource

// Naming a window after what it shows, unless the person named it.
extension SettingsModel {
    /// Whether the name is still one the app made up, and so may be replaced.
    private func hasPlaceholderName(_ item: Item) -> Bool {
        let name = item.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == autoNames[item.id]
            || isNumberedName(name)
    }

    /// A name such as "攝影機 3", in the language the app made it in.
    private func isNumberedName(_ name: String) -> Bool {
        let parts = L("攝影機 %@", "\u{1}").components(separatedBy: "\u{1}")
        guard parts.count == 2, name.hasPrefix(parts[0]), name.hasSuffix(parts[1]),
              name.count > parts[0].count + parts[1].count else { return false }
        let middle = name.dropFirst(parts[0].count).dropLast(parts[1].count)
        return middle.allSatisfy(\.isNumber)
    }

    private func setAutoName(_ name: String, for id: UUID, ifURLIs url: String) {
        guard !name.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
              items[index].url == url, hasPlaceholderName(items[index])
        else { return }
        items[index].name = name
        autoNames[id] = name
    }

    /// Called when a window's address changes: a YouTube address names the window after the
    /// video (or the channel, for a channel's live page) unless the user already named it.
    func urlChanged(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url
        let previous = previousURLs[id] ?? ""
        // Nothing was typed: the view only moved to another window.
        guard url != previous else { return }
        previousURLs[id] = url
        titleLookups[id]?.cancel()

        titleLookups[id] = Task { @MainActor [weak self] in
            // Wait for the typing or pasting to settle.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            // A window named before the app kept track: if the name is what the old address
            // would have produced, it was filled in automatically and may be replaced.
            let typed = item.name.trimmingCharacters(in: .whitespaces)
            if !self.hasPlaceholderName(item) {
                // Earlier versions named a channel's window after the handle in its address.
                if Self.handleName(for: previous) == typed || Self.handleName(for: url) == typed {
                    self.autoNames[id] = typed
                } else if let old = await Self.automaticName(for: previous), old == typed {
                    self.autoNames[id] = old
                }
            }
            guard !Task.isCancelled, let current = self.items.first(where: { $0.id == id }),
                  self.hasPlaceholderName(current), let name = await Self.automaticName(for: url),
                  !Task.isCancelled
            else { return }
            self.setAutoName(name, for: id, ifURLIs: url)
        }
    }

    /// Whether the address is one a name can be taken from.
    func canNameFromURL(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        switch StreamPlan.parse(item.url) {
        case .channel, .single(.youtube): return true
        default: return false
        }
    }

    /// Replaces the name with the one the address suggests, whatever the name was. From then
    /// on the name follows the address again.
    func nameFromURL(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url
        titleLookups[id]?.cancel()
        titleLookups[id] = Task { @MainActor [weak self] in
            let name = await Self.automaticName(for: url)
            guard let self, let index = self.items.firstIndex(where: { $0.id == id }), self.items[index].url == url else { return }
            guard let name, !name.isEmpty else {
                self.message = L("查不到這個網址的標題")
                return
            }
            self.items[index].name = name
            self.autoNames[id] = name
        }
    }

    /// The handle in a channel address, which is what windows used to be named after.
    private static func handleName(for url: String) -> String? {
        switch StreamPlan.parse(url) {
        case .channel(let channel): return channel.name
        case .single(.youtube(_, let page)): return StreamSource.youtubeHandle(inPage: page)
        default: return nil
        }
    }

    /// The name YouTube shows for an address: a video's title, or the channel's name for a
    /// channel and for a channel's live page. Nil for anything else, or when it cannot be fetched.
    private static func automaticName(for url: String) async -> String? {
        let plan = StreamPlan.parse(url)
        if case .channel(let channel) = plan {
            return await pageTitle(of: channel.home)
        }
        guard case .single(.youtube(_, let page)) = plan else { return nil }
        guard let lookup = StreamSource.youtubeTitleLookupURL(forPage: page) else {
            // ".../live": named after the channel, since the stream on it changes.
            return await pageTitle(of: page.deletingLastPathComponent())
        }
        guard let (data, response) = try? await URLSession.shared.data(from: lookup),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["title"] as? String
        else { return nil }
        return StreamSource.windowName(fromTitle: title)
    }

    /// The title a YouTube page announces for itself, which for a channel is the channel's name.
    private static func pageTitle(of page: URL) async -> String? {
        var request = URLRequest(url: page, timeoutInterval: 15)
        // Without a browser's name YouTube answers with a page that has no title in it.
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let pattern = try? Regex(#"<meta property="og:title" content="([^"]*)""#),
              let match = html.firstMatch(of: pattern), let found = match[1].substring
        else { return nil }
        var title = String(found)
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            title = title.replacingOccurrences(of: entity, with: character)
        }
        let name = StreamSource.windowName(fromTitle: title)
        return name.isEmpty ? nil : name
    }
}
