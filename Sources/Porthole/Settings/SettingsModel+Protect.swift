import Foundation

extension SettingsModel {
    var protectReady: Bool { ProtectClient.shared.account.isSet }
    /// Whether saving would change anything: a new host or key, or a new certificate to accept.
    var protectAccountChanged: Bool {
        ProtectAccount(host: protectHost, apiKey: protectKey) != ProtectClient.shared.account
            || ProtectClient.shared.certificateMismatch
    }

    func refreshProtectStatus() {
        let client = ProtectClient.shared
        if !client.account.isSet {
            protectStatus = L("未設定")
        } else if let problem = client.problem {
            protectStatus = "⚠︎ \(problem)"
        } else if client.listening {
            protectStatus = L("已連線，%@ 台攝影機", client.cameras.count)
        } else {
            protectStatus = L("連線中…")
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
        protectPickerNote = protectCameras.isEmpty ? L("讀取攝影機清單…") : nil
        Task { @MainActor in
            do {
                protectCameras = try await ProtectClient.shared.fetchCameras()
                protectPickerNote = protectCameras.isEmpty ? L("這台主控台沒有攝影機") : nil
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
        protectPickerNote = L("取得 %@ 的串流網址…", camera.title)
        Task { @MainActor in
            defer { protectBusy = false }
            do {
                let streams = try await ProtectClient.shared.streams(of: camera.id)
                guard !streams.addresses.isEmpty else {
                    protectPickerNote = L("%@ 沒有可用的串流", camera.title)
                    return
                }
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].url = streams.addresses.joined(separator: " ")
                    if items[index].name.isEmpty || items[index].name.hasPrefix(L("攝影機")) || items[index].name.hasPrefix(L("視窗##singular")) {
                        items[index].name = camera.title
                    }
                }
                protectPickerFor = nil
                message = L("已填入 %@ 的 %@ 種畫質，按「儲存並連線」生效", camera.title, streams.addresses.count)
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
                ? L("還沒連上 Protect，連上後會依網址找出這個視窗是哪一台攝影機。")
                : L("這個視窗的網址不是這台主控台的攝影機串流，不會收到事件。可以用「來源」頁的「從 Protect 加入攝影機…」重新填網址。")
        }
        let action = reaction.action == .zoom ? L("放大##in-sentence") : L("閃%@框", reaction.color.title)
        let what = reaction.kinds.isEmpty ? L("（沒選任何事件）") : ProtectEventKind.allCases.filter(reaction.kinds.contains).map(\.title).joined(separator: L("、"))
        let size = reaction.action == .zoom ? L("放大的尺寸照「滑鼠」頁的放大尺寸。") : ""
        return L("%@ 偵測到%@時，視窗%@ %@ 秒。%@", camera.title, what, action, reaction.seconds, size)
    }
}
