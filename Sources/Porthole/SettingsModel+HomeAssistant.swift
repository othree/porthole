import Foundation

extension SettingsModel {
    /// Takes effect at once, with the broker already saved.
    var homeAssistantOn: Bool {
        get { HomeAssistantLink.shared.account.enabled }
        set {
            let saved = HomeAssistantLink.shared.account
            HomeAssistantLink.shared.setAccount(enabled: newValue, host: saved.host, username: saved.username, password: saved.password)
            objectWillChange.send()
        }
    }

    /// Whether saving would change anything.
    var homeAssistantChanged: Bool {
        let saved = HomeAssistantLink.shared.account
        return homeAssistantHost != saved.host || homeAssistantUser != saved.username || homeAssistantPassword != saved.password
    }

    var homeAssistantStatus: String {
        let link = HomeAssistantLink.shared
        if link.connected { return L("已連線") }
        if let problem = link.problem { return "⚠︎ \(problem)" }
        if link.account.endpoint == nil { return link.account.host.isEmpty ? L("未設定") : "⚠︎ " + L("主機的格式不對") }
        return L("連線中…")
    }

    func saveHomeAssistant() {
        let link = HomeAssistantLink.shared
        link.setAccount(enabled: true, host: homeAssistantHost, username: homeAssistantUser, password: homeAssistantPassword)
        homeAssistantHost = link.account.host
        homeAssistantUser = link.account.username
        objectWillChange.send()
    }
}
