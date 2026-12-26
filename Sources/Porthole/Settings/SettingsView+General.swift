import AppKit
import SwiftUI

// The General pages: windows, shortcuts, connections and the app.
extension SettingsView {
    var general: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.generalTab) {
                Text(L("視窗")).tag(SettingsModel.GeneralTab.windows)
                Text(L("快捷鍵##tab")).tag(SettingsModel.GeneralTab.shortcuts)
                Text(L("連線##tab")).tag(SettingsModel.GeneralTab.connections)
                Text("App").tag(SettingsModel.GeneralTab.app)
            }
            .modifier(TabBar(width: 380))

            Form {
                switch model.generalTab {
                case .windows: windowOptions
                case .shortcuts: shortcutOptions
                case .connections: connectionOptions
                case .app: appOptions
                }
            }
            .formStyle(.grouped)
            // Each tab starts at its top.
            .id(model.generalTab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// How windows behave, and their groups.
    @ViewBuilder
    private var windowOptions: some View {
        Section {
            Toggle(L("拖曳時貼齊格線"), isOn: model.generalBinding(\.snapEnabled))
            Toggle(L("一律使用預設尺寸"), isOn: model.generalBinding(\.defaultGridOnly) {
                WidgetGrid.shared.apply()
                WidgetGrid.shared.measure()
            })
            Toggle(L("看不到時自動暫停"), isOn: model.generalBinding(\.pauseWhenHidden))
            Toggle(L("同時只讓一個視窗有聲音"), isOn: model.generalBinding(\.oneSoundAtATime) { model.groupsChanged() })
            Toggle(L("播放、暫停和靜音時聲音淡入淡出"), isOn: model.generalBinding(\.fadeSound))
            Toggle(L("別的 app 全螢幕時，置頂視窗退到後面"), isOn: model.generalBinding(\.yieldToFullScreen) {
                model.fullScreenOptionChanged()
            })
        } header: {
            Text(L("視窗"))
        } footer: {
            footnote(L("看不到超過 3 秒的視窗會暫停，有聲音的除外。"), more: L("""
            視窗尺寸和格線會配合桌面上的小工具自動測量；桌面沒有小工具時沿用上次量到的尺寸。打開「一律使用預設尺寸」就不測量，固定用一格 180 點。
            視窗在別的桌面或被整個蓋住超過 3 秒就暫停，看得到時自動繼續。
            聲音開著的視窗不會被暫停。
            全螢幕的影片或 app 會蓋過同一個螢幕上的置頂視窗，結束後視窗回到最上層。
            同時只有一個視窗有聲音：最後播放或開聲音的那個。其他開著聲音的視窗暫時讓出，它停下來時就拿回聲音；你自己按的靜音不會被改動。群組裡的視窗改用群組的設定。
            """))
        }
        Section {
            ForEach(model.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("", text: model.groupBinding(group.id, \.name), prompt: Text(L("群組名稱")))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .help(L("點一下改名稱"))
                            .accessibilityLabel(L("群組名稱"))
                        Button { model.removeGroup(group.id) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(L("刪除群組，裡面的視窗不會被刪除"))
                        .accessibilityLabel(L("刪除群組「%@」", group.name.isEmpty ? L("未命名群組") : group.name))
                    }
                    HStack(spacing: 16) {
                        Toggle(L("只播放一個"), isOn: model.groupBinding(group.id, \.onePlaying))
                        Toggle(L("只有一個有聲音"), isOn: model.groupBinding(group.id, \.oneSound))
                        Spacer()
                        Text(L("%@ 個視窗", model.items.filter { model.groupID(of: $0.id) == group.id }.count))
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                }
                .padding(.vertical, 2)
            }
            HStack {
                if model.groups.isEmpty {
                    Text(L("還沒有群組")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("新增群組")) { model.addGroup() }
            }
        } header: {
            Text(L("群組"))
        } footer: {
            footnote(L("在視窗的「顯示」頁選擇群組，或在側邊欄把視窗拖進群組。"), more: L("""
            在視窗的「顯示」頁選擇它的群組。每個群組各自計算，不同群組可以同時各有一個在播放、各有一個有聲音。
            只播放一個：播放群組裡的一個視窗時，其他的會暫停，要自己按播放才會再播。
            只有一個有聲音：和上面的規則一樣，但只在群組裡計算。
            """))
        }
    }

    /// The keys that work in any app.
    @ViewBuilder
    private var shortcutOptions: some View {
        Section {
            Toggle(L("使用快捷鍵"), isOn: model.generalBinding(\.hotKeysEnabled) { model.hotKeysChanged() })
            ForEach(HotKeyAction.allCases, id: \.self) { action in
                LabeledContent(action.title) {
                    shortcutRecorder(action)
                }
                .disabled(!model.hotKeysEnabled)
            }
            if let hint = model.recordingHint, model.recording != nil {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(L("恢復預設")) { model.resetShortcuts() }
                    .disabled(!model.hotKeysEnabled)
            }
        } footer: {
            footnote(L("""
            點快捷鍵後按下新的組合鍵；按 esc 取消，按 delete 清除。在任何 app 裡都能用。
            暫時隱藏的視窗不會記住，重新啟動 app 後會回來。
            """))
        }
    }

    /// A button showing a shortcut; clicked, it waits for the keys of a new one.
    @ViewBuilder
    private func shortcutRecorder(_ action: HotKeyAction) -> some View {
        let shortcut = model.shortcut(for: action)
        let recording = model.recording == action
        let failed = shortcut.map { model.failedShortcuts.contains($0) } ?? false
        HStack(spacing: 6) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(L("這組按鍵被其他 app 或系統佔用了，換一組吧"))
                    .accessibilityLabel(L("這組按鍵被其他 app 或系統佔用了，換一組吧"))
            }
            Button {
                recording ? model.stopRecording() : model.startRecording(action)
            } label: {
                Text(recording ? L("按下快捷鍵…") : shortcut?.text ?? L("未設定"))
                    .kerning(recording || shortcut == nil ? 0 : 1.5)
                    .foregroundStyle(recording ? Color.accentColor : shortcut == nil ? .secondary : .primary)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 96)
            }
            .controlSize(.large)
            // Always there, unseen when there is nothing to clear, so the buttons line up.
            let clearable = shortcut != nil && !recording
            Button {
                model.setShortcut(nil, for: action)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("清除這個快捷鍵"))
            .accessibilityLabel(L("清除這個快捷鍵"))
            .accessibilityHidden(!clearable)
            .opacity(clearable ? 1 : 0)
            .disabled(!clearable)
        }
    }

    /// What the app connects to.
    @ViewBuilder
    private var connectionOptions: some View {
        Section {
            TextField(L("主機"), text: $model.protectHost, prompt: Text("192.168.1.1"))
            SecureField(L("API 金鑰"), text: $model.protectKey, prompt: Text(L("在主控台建立")))
            LabeledContent(L("狀態")) {
                HStack(spacing: 10) {
                    Text(model.protectStatus)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    if model.protectAccountChanged {
                        Button(L("儲存並連線")) { model.saveProtectAccount() }
                    } else if model.protectReady {
                        Button(L("重新連線")) { ProtectClient.shared.restart(); model.refreshProtectStatus() }
                    }
                }
            }
        } header: {
            Text("UniFi Protect")
        } footer: {
            footnote(L("在 UniFi 主控台的「設定 › Control Plane › Integrations」建立 API 金鑰。"), more: L("""
            在 UniFi 主控台的「設定 › Control Plane › Integrations」建立 API 金鑰。
            設定後，可以在視窗的「來源」頁直接挑攝影機，也能讓視窗在門鈴響、偵測到人或車時放大或閃框。
            金鑰和串流網址一樣，存在只有你能讀的檔案裡。
            """))
        }
        homeAssistant
        Section {
            LabeledContent("yt-dlp") {
                HStack(spacing: 10) {
                    Text(model.ytdlpStatus)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    if !model.ytdlpInstalled {
                        Button(L("安裝")) { model.installOrUpdateYTDLP() }
                            .disabled(model.ytdlpBusy)
                    }
                }
            }
            .onAppear { model.refreshYTDLP() }
            // The daily update runs in the background, also while this page is open.
            .onReceive(NotificationCenter.default.publisher(for: YTDLP.didChange)) { _ in model.refreshYTDLP() }
            if model.ytdlpInstalled {
                LabeledContent(L("版本")) {
                    Text(model.ytdlpVersion ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent(L("上次檢查更新")) {
                    HStack(spacing: 10) {
                        Text(model.ytdlpChecked ?? L("還沒檢查過")).foregroundStyle(.secondary)
                        Button(L("立即更新")) { model.installOrUpdateYTDLP() }
                            .disabled(model.ytdlpBusy)
                    }
                }
            }
        } header: {
            Text("YouTube")
        } footer: {
            footnote(L("""
            有 yt-dlp 時，YouTube 用系統播放器播放，比內嵌播放器省資源，也才能列出頻道的直播。
            app 每天自動檢查更新。
            """))
        }
    }

    private var homeAssistant: some View {
        Section {
            Toggle(L("讓 Home Assistant 控制視窗"), isOn: Binding(
                get: { model.homeAssistantOn }, set: { model.homeAssistantOn = $0 }
            ))
            if model.homeAssistantOn {
                TextField(L("MQTT 主機"), text: $model.homeAssistantHost, prompt: Text("homeassistant.local"))
                TextField(L("使用者名稱"), text: $model.homeAssistantUser, prompt: Text("porthole"))
                SecureField(L("密碼"), text: $model.homeAssistantPassword)
                LabeledContent(L("狀態")) {
                    HStack(spacing: 10) {
                        Text(model.homeAssistantStatus)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                        if model.homeAssistantChanged {
                            Button(L("儲存並連線")) { model.saveHomeAssistant() }
                        }
                    }
                }
            }
        } header: {
            Text("Home Assistant")
        } footer: {
            footnote(L("需要 Home Assistant 的 MQTT 整合和 Mosquitto broker。"), more: L("""
            需要 Home Assistant 的 MQTT 整合和 Mosquitto broker。連上後會自動出現 Porthole 裝置，可以控制每個視窗的顯示、播放、音量和放大。
            只會送出視窗的名稱和狀態，不會送出串流網址。主機以 mqtts:// 開頭時連線會加密，否則沒有加密，請只在信任的網路使用。
            """))
        }
    }

    /// The app itself: its language, starting it, what it keeps, removing it.
    @ViewBuilder
    private var appOptions: some View {
        Section {
            Picker(L("語言"), selection: model.language) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                caption(L("選單和設定立刻換成新的語言，其他地方在重新啟動後更新。"))
                Spacer()
                if Bundle.main.bundlePath.hasSuffix(".app") {
                    Button(L("重新啟動")) { model.relaunch() }
                        // Restarting would drop changes to a window not yet saved.
                        .disabled(model.hasUnsavedChanges)
                        .help(model.hasUnsavedChanges ? L("有尚未儲存的修改，請先儲存再重新啟動") : "")
                }
            }
        }
        Section(L("啟動")) {
            if model.canLaunchAtLogin {
                Toggle(L("登入時啟動"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            } else {
                caption(L("從 app 啟動時才能設定登入時啟動。"))
            }
        }
        Section {
            LabeledContent(L("快取")) {
                HStack(spacing: 10) {
                    Text(model.cacheSize).foregroundStyle(.secondary)
                    Button(L("清除快取")) { model.clearCaches() }
                }
            }
        } header: {
            Text(L("儲存空間"))
        } footer: {
            footnote(L("快取是下載過的網路圖片、各視窗最後的畫面和網頁快取，清掉後需要時會重新下載。"))
        }
        .onAppear { model.measureCaches() }
        // On its own, away from the button that only clears the caches.
        Section {
            HStack {
                Spacer()
                Button(L("解除安裝 Porthole…"), role: .destructive) { model.uninstall() }
            }
        } footer: {
            footnote(L("解除安裝會刪除 Porthole 在這台 Mac 上存的所有東西，再把 app 移到垃圾桶。"))
        }
    }
}
