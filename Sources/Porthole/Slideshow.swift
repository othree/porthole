import AppKit
import StreamSource

/// How long each picture of a slideshow stays.
enum SlideInterval: String, Codable, CaseIterable {
    case fiveSeconds, tenSeconds, thirtySeconds, minute, fiveMinutes, quarterHour, hour

    var seconds: TimeInterval {
        switch self {
        case .fiveSeconds: 5
        case .tenSeconds: 10
        case .thirtySeconds: 30
        case .minute: 60
        case .fiveMinutes: 5 * 60
        case .quarterHour: 15 * 60
        case .hour: 60 * 60
        }
    }

    var title: String {
        switch self {
        case .fiveSeconds: L("5 秒")
        case .tenSeconds: L("10 秒")
        case .thirtySeconds: L("30 秒")
        case .minute: L("1 分鐘")
        case .fiveMinutes: L("5 分鐘")
        case .quarterHour: L("15 分鐘")
        case .hour: L("1 小時")
        }
    }
}

// A list or folder of pictures goes through them in turn.
extension PlayerWindowController {
    /// Showing a picture, with more to turn to.
    var isSlideshow: Bool {
        // A picture from the web without a picture's file type counts once it showed as one.
        choices.count > 1 && shownPicture != nil
    }

    /// Starts the wait for the next picture. Called each time a picture is put up.
    func scheduleSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        guard isSlideshow else { return }
        let interval = config.slideInterval.seconds
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.slideDue()
        }
        timer.tolerance = min(interval * 0.2, 5)
        slideTimer = timer
    }

    private func slideDue() {
        guard isSlideshow else { return }
        // Nobody to see it, or paused: the picture stays, and it is asked again after another wait.
        guard panel.isVisible, darkReasons.isEmpty, !userPaused, !schedulePaused, !autoPaused else {
            return scheduleSlide()
        }
        nextSlide()
    }

    /// Puts up the next picture: the following one, or with shuffle any other.
    func nextSlide() {
        // A folder is scanned off the main thread, so large or network folders do not stall the UI.
        if let folder = listFile, StreamPlan.isFolder(folder) {
            let generation = listGeneration
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let pictures = StreamPlan.pictures(inFolder: folder)
                DispatchQueue.main.async {
                    guard let self, generation == self.listGeneration, self.isSlideshow else { return }
                    if pictures != self.entries, !pictures.isEmpty {
                        self.entries = pictures
                        self.rebuildChoices()
                    }
                    self.advanceSlide()
                }
            }
            return
        }
        advanceSlide()
    }

    private func advanceSlide() {
        let keys = choices.map(\.key)
        let next = config.slideShuffle
            ? keys.filter { $0 != currentKey }.randomElement()
            : StreamRotation.next(keys: keys, current: currentKey, previousIndex: keys.firstIndex { $0 == currentKey }, skipped: 0)
        guard let next else { return }
        select(next, byUser: false)
    }
}
