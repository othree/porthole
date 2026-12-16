import Foundation

extension SettingsModel {
    var protectReady: Bool { ProtectClient.shared.account.isSet }
    var protectAccountChanged: Bool {
        ProtectAccount(host: protectHost, apiKey: protectKey) != ProtectClient.shared.account
    }

    func refreshProtectStatus() {
        let client = ProtectClient.shared
        if !client.account.isSet {
            protectStatus = "未設定"
        } else if let problem = client.problem {
            protectStatus = "⚠︎ \(problem)"
        } else if client.listening {
            protectStatus = "已連線，\(client.cameras.count) 台攝影機"
        } else {
            protectStatus = "連線中…"
        }
        objectWillChange.send()
    }

    /// Keeps the host and key, and connects with them.
    func saveProtectAccount() {
        let account = ProtectAccount(
            host: protectHost.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: protectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        protectHost = account.host
        protectKey = account.apiKey
        ProtectClient.shared.setAccount(account)
        refreshProtectStatus()
    }

    // MARK: Picking a camera

    func openProtectPicker(for id: UUID) {
        protectPickerFor = id
        protectCameras = ProtectClient.shared.cameras
        protectPickerNote = protectCameras.isEmpty ? "讀取攝影機清單…" : nil
        Task { @MainActor in
            do {
                protectCameras = try await ProtectClient.shared.fetchCameras()
                protectPickerNote = protectCameras.isEmpty ? "這台主控台沒有攝影機" : nil
            } catch {
                protectPickerNote = error.localizedDescription
            }
        }
    }

    /// Fills the window's address with the camera's high, medium and low streams, turning on
    /// the ones that are off, and names the window after the camera if it has no name.
    func pick(_ camera: ProtectCamera) {
        guard let id = protectPickerFor else { return }
        protectBusy = true
        protectPickerNote = "取得 \(camera.title) 的串流網址…"
        Task { @MainActor in
            defer { protectBusy = false }
            do {
                let streams = try await ProtectClient.shared.streams(of: camera.id)
                guard !streams.addresses.isEmpty else {
                    protectPickerNote = "\(camera.title) 沒有可用的串流"
                    return
                }
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].url = streams.addresses.joined(separator: " ")
                    if items[index].name.isEmpty || items[index].name.hasPrefix("攝影機") || items[index].name.hasPrefix("視窗") {
                        items[index].name = camera.title
                    }
                }
                protectPickerFor = nil
                message = "已填入 \(camera.title) 的 \(streams.addresses.count) 種畫質，按「儲存並連線」生效"
            } catch {
                protectPickerNote = error.localizedDescription
            }
        }
    }
}

extension SettingsModel {
    /// Says which camera the window's events come from, or why there is none.
    func protectMatch(for id: UUID, reaction: ProtectReaction) -> String {
        let address = items.first { $0.id == id }?.url ?? ""
        guard let camera = ProtectClient.shared.camera(forAddress: address) else {
            return ProtectClient.shared.cameras.isEmpty
                ? "還沒連上 Protect，連上後會依網址找出這個視窗是哪一台攝影機。"
                : "這個視窗的網址不是這台主控台的攝影機串流，不會收到事件。可以用「來源」頁的「從 Protect 加入攝影機…」重新填網址。"
        }
        let action = reaction.action == .zoom ? "放大" : "閃\(reaction.color.title)框"
        let what = reaction.kinds.isEmpty ? "（沒選任何事件）" : ProtectEventKind.allCases.filter(reaction.kinds.contains).map(\.title).joined(separator: "、")
        let size = reaction.action == .zoom ? "放大的尺寸照「按住放大」的設定，關閉時用 6×3。" : ""
        return "\(camera.title) 偵測到\(what)時，視窗\(action) \(reaction.seconds) 秒。\(size)"
    }
}
