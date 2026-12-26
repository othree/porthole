import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// The streams a window can choose from: a channel's broadcasts or a list, and moving between them.

extension PlayerWindowController {
    // MARK: Saved lists

    /// A channel's live streams as last fetched, kept between launches so the window can
    /// start playing at once instead of waiting for the list.
    struct SavedChannel: Codable {
        struct Item: Codable {
            var id: String
            var title: String
        }

        var loaded: Date
        var items: [Item]
        /// What the channel calls itself. Missing in lists saved by older versions.
        var name: String?
    }

    func saveChannelLists() {
        let wanted = Set(channels.map(\.streams.absoluteString))
        let kept = channelLists.filter { wanted.contains($0.key) }
        Preferences.setChannelStreams(try? JSONEncoder().encode(kept), for: id)
    }

    /// Reads the saved lists of this window's channels, for those not fetched yet.
    func restoreChannelLists() {
        guard let data = Preferences.channelStreams(for: id),
              let saved = try? JSONDecoder().decode([String: SavedChannel].self, from: data)
        else { return }
        var restored = 0
        for channel in channels where channelLists[channel.streams.absoluteString] == nil {
            if let list = saved[channel.streams.absoluteString] {
                channelLists[channel.streams.absoluteString] = list
                restored += list.items.count
            }
        }
        if restored > 0 {
            log(L("[%@] 用上次存的直播清單（%@ 個）", config.name, restored))
        }
    }

    /// Turns the entries into choices: a channel becomes its live streams, anything else stays one choice.
    func rebuildChoices() {
        if fetchedTitles.isEmpty {
            // Titles looked up in earlier launches.
            fetchedTitles = Preferences.streamTitles
        }
        choices = StreamChoice.build(
            from: entries, canListChannels: YTDLP.shared.locate() != nil,
            live: { [channelLists] channel in
                (channelLists[channel.streams.absoluteString]?.items ?? []).map { .init(id: $0.id, title: $0.title) }
            },
            channelName: { [channelLists] in channelLists[$0.streams.absoluteString]?.name },
            title: { [fetchedTitles] in fetchedTitles[$0] }
        )
        fetchTitles(for: entries.filter { $0.channel == nil })
    }


    // MARK: Several streams to choose from

    /// Plays from a list of entries, fetching the live streams of the channels among them first if needed.
    func startList(_ list: [StreamPlan.Entry]) {
        entries = list
        startListTimer()
        guard channel != nil, YTDLP.shared.locate() != nil else {
            rebuildChoices()
            return playCurrentChoice()
        }
        restoreChannelLists()
        rebuildChoices()
        let age = -(choicesLoaded ?? .distantPast).timeIntervalSinceNow
        // Wait while a channel's list is missing, or the window would start on a later entry.
        guard !choices.isEmpty, choicesLoaded != nil else {
            showIdle(L("正在取得直播清單…"), retryLater: false)
            return loadChannels { [weak self] in
                guard let self, self.panel.isVisible else { return }
                self.playCurrentChoice()
            }
        }
        // Start with what is at hand. Old lists are refreshed meanwhile; a stream that has
        // ended since is noticed when it is looked up, and skipped.
        playCurrentChoice()
        if listsAreStale || age >= Self.listRefreshInterval {
            listsAreStale = false
            loadChannels { [weak self] in self?.playIfIdle() }
        }
    }

    /// The window's address was edited. While what is playing is still in it, only the list
    /// changes and playback goes on; otherwise the window starts over.
    func addressChanged() {
        guard panel.isVisible, !idle, current.source != .empty, current.source != .invalid else { return reconnect() }
        let list: [StreamPlan.Entry]
        switch StreamPlan.parse(settings.url(for: id)) {
        case .single(let source):
            guard source == current.source else { return reconnect() }
            list = []
        case .list(let entries):
            list = entries
        case .channel(let channel):
            list = [StreamPlan.Entry(channel: channel, name: nil, text: channel.home.absoluteString, source: .empty)]
        case .file:
            return reconnect()
        }
        entries = list
        rebuildChoices()
        let playing = choices.first { $0.key == currentKey && $0.source == current.source }
            ?? choices.first { $0.source == current.source }
        guard list.isEmpty || playing != nil else { return reconnect() }

        currentKey = playing?.key
        listFile = nil
        skipped = 0
        // Listings on their way are for the old list.
        listGeneration += 1
        picker.model.refreshing = false
        listTimer?.invalidate()
        listTimer = nil
        log(L("[%@] 清單有更新，繼續播放", config.name))
        scheduleSlide()
        // One picture has nothing to pause; several do.
        updatePauseButton()
        guard !list.isEmpty else { return }
        startListTimer()
        // A channel just added has no list yet.
        if channel != nil, -(choicesLoaded ?? .distantPast).timeIntervalSinceNow >= Self.listRefreshInterval {
            loadChannels { [weak self] in self?.playIfIdle() }
        }
    }

    func playIfIdle() {
        // Not while nobody can see the screen; the timer asks again later.
        guard idle, panel.isVisible, darkReasons.isEmpty, !schedulePaused else { return }
        skipped = 0
        playCurrentChoice()
    }

    /// Reads the list file. Nil when it cannot be read.
    func readListFile() -> [StreamPlan.Entry]? {
        guard let listFile else { return nil }
        // A folder is a slideshow of the pictures in it.
        if StreamPlan.isFolder(listFile) {
            let pictures = StreamPlan.pictures(inFolder: listFile)
            if pictures.isEmpty { log(L("[%@] 資料夾裡沒有圖片：%@", config.name, listFile.lastPathComponent)) }
            return pictures
        }
        guard let text = try? String(contentsOf: listFile, encoding: .utf8) else {
            log(L("[%@] 讀不到清單檔案 %@", config.name, listFile.lastPathComponent))
            return nil
        }
        return StreamPlan.entries(inFile: text)
    }

    func startListTimer() {
        listTimer = Timer.scheduledTimer(withTimeInterval: Self.listRefreshInterval, repeats: true) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            // Pick up edits to the list file.
            if self.listFile != nil, let list = self.readListFile(), list != self.entries {
                self.entries = list
                self.rebuildChoices()
                log(L("[%@] 清單檔案有更新，現在 %@ 個串流", self.config.name, self.choices.count))
            }
            if self.channel != nil {
                // Keep the lists current; start playing if a stream appeared while there was none.
                self.loadChannels { [weak self] in self?.playIfIdle() }
            } else {
                self.playIfIdle()
            }
        }
        listTimer?.tolerance = 30
    }

    /// Fetches the live streams of every channel, side by side. A channel whose fetch fails keeps its old list.
    func loadChannels(then: @escaping () -> Void) {
        let wanted = channels
        guard !wanted.isEmpty, YTDLP.shared.locate() != nil else {
            rebuildChoices()
            return then()
        }
        let name = config.name
        var pending = wanted.count
        let generation = listGeneration
        for channel in wanted {
            YTDLP.shared.liveStreams(for: channel.streams) { [weak self] result in
                // The address changed, or the window was closed, while the listing was on its way.
                guard let self, generation == self.listGeneration else { return }
                switch result {
                case .success(let list):
                    self.channelLists[channel.streams.absoluteString] = SavedChannel(
                        loaded: Date(),
                        items: list.map { .init(id: $0.id, title: StreamSource.windowName(fromTitle: $0.title, limit: 48)) },
                        // A channel with nothing on air does not tell its name; keep the one known.
                        name: list.first?.channel ?? self.channelLists[channel.streams.absoluteString]?.name
                    )
                    log(L("[%@] %@ 有 %@ 個直播", name, channel.name, list.count))
                case .failure(let error):
                    log(L("[%@] 無法取得 %@ 的直播清單：%@", name, channel.name, error.localizedDescription))
                }
                pending -= 1
                guard pending == 0 else { return }
                // A hidden window still keeps the list and tells whoever asked; it just plays nothing.
                self.saveChannelLists()
                self.rebuildChoices()
                then()
            }
        }
    }

    /// Plays the stream chosen last time, or the first one.
    func playCurrentChoice() {
        let key = currentKey ?? config.selectedStream
        guard let choice = choices.first(where: { $0.key == key }) ?? choices.first else {
            return showIdle(channel != nil ? L("目前沒有直播") : L("清單是空的"), retryLater: true)
        }
        currentKey = choice.key
        log(L("[%@] 播放「%@」", config.name, choice.title))
        play(choice.source)
    }

    /// Switches to one of the choices: the user's pick, or the next one after a stream ended.
    func select(_ key: String, byUser: Bool = true) {
        guard let choice = choices.first(where: { $0.key == key }) else { return }
        // Picking what is already on does not start it over, unless it is in trouble.
        if byUser, key == currentKey, choice.source == current.source, !needsRecovery {
            if userPaused { return togglePause() }
            if !isPaused { return }
        }
        currentKey = key
        settings.update(id) { $0.selectedStream = key }
        nativeFailures = 0
        if byUser {
            skipped = 0
            // The paused picture belongs to the stream being left.
            clearPoster()
        }
        playCurrentChoice()
    }

    /// The current stream ended or cannot be played: move on to the next one.
    func advance() {
        skipped += 1
        nativeFailures = 0
        let oldIndex = choices.firstIndex { $0.key == currentKey }
        let pickNext = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            let next = StreamRotation.next(
                keys: self.choices.map(\.key), current: self.currentKey, previousIndex: oldIndex, skipped: self.skipped
            )
            guard let next else {
                return self.showIdle(self.channel != nil ? L("目前沒有直播") : L("清單裡目前沒有可播放的串流"), retryLater: true)
            }
            self.select(next, byUser: false)
        }
        // A stream that ended is a reason to look at the channel again, but not more than once a minute.
        if channel != nil, -(choicesLoaded ?? .distantPast).timeIntervalSinceNow > 60 {
            showIdle(L("正在取得直播清單…"), retryLater: false)
            loadChannels(then: pickNext)
        } else {
            pickNext()
        }
    }

    /// Shows a message in place of the picture. With `retryLater` the timer starts playback again.
    func showIdle(_ text: String, retryLater: Bool) {
        sourceGeneration += 1
        stopNative()
        stream.stop()
        videoView.setWebView(nil)
        webView = nil
        youtubeMode = nil
        current.source = .empty
        // A window that starts paused keeps waiting for its source; anything else is no longer paused.
        if !startPaused {
            setUserPaused(false)
        }
        updatePauseButton()
        idle = retryLater
        if retryLater {
            log(L("[%@] %@，%@ 分鐘後再試", config.name, text, Int(Self.listRefreshInterval / 60)))
        }
        // While a list is only being fetched, the picture from the last run stays.
        if retryLater || !launchPosterShown {
            clearPoster()
        }
        videoView.showMessage(text)
    }

    /// Whether a click on the window has anything to offer.
    var hasChoices: Bool { inPlaylist && YTDLP.shared.locate() != nil || !choices.isEmpty }

    /// The menu shown when the window is clicked: the streams to choose from.
    func choiceMenu() -> NSMenu? {
        guard hasChoices else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if choices.isEmpty {
            let item = NSMenuItem(title: L("目前沒有直播##menu"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        let sections = StreamChoice.sections(of: choices)
        for section in sections {
            if sections.count > 1 {
                menu.addItem(.sectionHeader(title: section.heading))
            }
            for choice in section.choices {
                menu.addItem(ActionItem(choice.title, checked: choice.key == currentKey) { [weak self] in
                    self?.select(choice.key)
                })
            }
        }
        if channel != nil {
            menu.addItem(.separator())
            menu.addItem(ActionItem(L("重新整理清單")) { [weak self] in
                guard let self else { return }
                self.loadChannels { [weak self] in self?.playIfIdle() }
            })
        }
        return menu
    }

    /// Looks up the titles of YouTube entries that were given no name, for the menu. One after
    /// the other, since a list may have dozens, and none that is already being looked up.
    func fetchTitles(for entries: [StreamPlan.Entry]) {
        var wanted: [(key: String, lookup: URL)] = []
        for entry in entries where entry.name == nil && fetchedTitles[entry.text] == nil {
            guard case .youtube(_, let page) = entry.source,
                  let lookup = StreamSource.youtubeTitleLookupURL(forPage: page),
                  titlesLoading.insert(entry.text).inserted
            else { continue }
            wanted.append((entry.text, lookup))
        }
        guard !wanted.isEmpty else { return }
        Task { @MainActor [weak self] in
            var found: [String: String] = [:]
            for (key, lookup) in wanted {
                let answer = try? await URLSession.shared.data(for: URLRequest(url: lookup, timeoutInterval: 15))
                guard let self else { break }
                self.titlesLoading.remove(key)
                guard let data = answer?.0,
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let title = object["title"] as? String
                else { continue }
                let short = StreamSource.windowName(fromTitle: title, limit: 48)
                found[key] = short
                self.fetchedTitles[key] = short
                if let index = self.choices.firstIndex(where: { $0.key == key }) {
                    self.choices[index].title = short
                }
            }
            // Written once, not per title.
            if !found.isEmpty {
                Preferences.streamTitles.merge(found) { $1 }
            }
        }
    }
}
