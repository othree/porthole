import AppKit
import SwiftUI

// A window's Mouse page: what clicks do, and what "open" opens.
extension SettingsView {
    func mouse(index: Int, id: UUID) -> some View {
        Form {
            if model.configs[id] == nil {
                Section {
                    caption(L("這個視窗還沒儲存。按「儲存並連線」之後就能設定單擊、雙擊和長按。"))
                }
            } else {
                mouseActions(id: id)
            }
            openSettings(index: index)
        }
        .formStyle(.grouped)
    }

    private func mouseActions(id: UUID) -> some View {
        Section {
            mousePicker(.click, id: id, \.onClick)
            mousePicker(.doubleClick, id: id, \.onDoubleClick)
            mousePicker(.hold, id: id, \.onHold)
            // The window menu and Home Assistant enlarge too, whatever a hold does.
            Picker(L("放大尺寸"), selection: model.binding(id, \.holdZoom)) {
                ForEach(HoldZoom.sizes, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("放大時解除靜音"), isOn: model.binding(id, \.unmuteWhenLarge))
        } footer: {
            footnote(L("長按是按住約 0.3 秒不動。要移動視窗，按著 ⌘ 拖曳就不會觸發這些動作。"), more: L("""
            單擊有設定動作、雙擊也有時，單擊要等一下（系統的雙擊間隔）才執行，確定不是雙擊。
            按下後馬上拖曳是移動視窗；按著 ⌘ 拖曳則一定是移動，不會觸發單擊、雙擊或長按。按著 ⌥ 也一樣，而且不貼齊格線。
            長按是按住約 0.3 秒不動。「暫時放大」和「按住時聽聲音」放開就恢復。
            這三項改了立刻生效。
            """))
        }
    }

    private func mousePicker(_ gesture: MouseGesture, id: UUID, _ keyPath: WritableKeyPath<WindowConfig, MouseAction>) -> some View {
        Picker(gesture.title, selection: model.binding(id, keyPath)) {
            ForEach(MouseAction.choices(for: gesture), id: \.self) { Text($0.title).tag($0) }
        }
    }

    /// What "open" opens. Kept with the other unsaved edits, so it is there for new windows too.
    func openSettings(index: Int) -> some View {
        Section {
            HStack(spacing: 8) {
                let action = model.items[index].doubleClick
                if let icon = action.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                Text(action.appName ?? L("預設 app"))
                    .foregroundStyle(action.appPath == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                Button(L("選擇 app…")) { model.chooseApp(for: model.items[index].id) }
                Button(L("清除")) {
                    model.items[index].doubleClick.appPath = nil
                    model.items[index].doubleClick.profile = nil
                }
                .disabled(action.appPath == nil)
            }
            let found = model.browserProfiles(forAppAt: model.items[index].doubleClick.appPath)
            let profiles = found.profiles
            if let problem = found.problem {
                // macOS will not let the list be read: the user can hand the file over, or type the folder.
                LabeledContent("Profile") {
                    HStack(spacing: 10) {
                        TextField("Profile", text: Binding(
                            get: { model.items[index].doubleClick.profile ?? "" },
                            set: { model.items[index].doubleClick.profile = $0.isEmpty ? nil : $0 }
                        ), prompt: Text(L("或直接填：Default、Profile 1…")))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        Button(L("讀取 profile 清單…")) { model.readBrowserProfiles(for: model.items[index].id) }
                    }
                }
                caption(L("""
                %@
                讀取清單：按「讀取 profile 清單…」，在跳出的視窗選「Local State」檔案。只授權這一個檔案、這一次，清單會記下來。
                自己填：填 profile 的資料夾名稱。在瀏覽器開 chrome://version，「設定檔路徑」的最後一段就是。
                """, problem))
            }
            if !profiles.isEmpty {
                Picker("Profile", selection: $model.items[index].doubleClick.profile) {
                    Text(L("不指定（用上次的）")).tag(String?.none)
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(String?.some(profile.directory))
                    }
                }
                if found.remembered {
                    HStack {
                        Spacer()
                        Button(L("重新讀取 profile 清單…")) { model.readBrowserProfiles(for: model.items[index].id) }
                            .help(L("清單是上次讀取時記下來的。在瀏覽器新增或改名 profile 之後，按這裡更新"))
                    }
                }
            }
            TextField(L("網址或參數"), text: $model.items[index].doubleClick.argument,
                      prompt: Text("https://192.168.0.1/protect/dashboard"))
            Toggle(L("執行前先確認"), isOn: Binding(
                get: { model.items[index].doubleClick.confirm ?? false },
                set: { model.items[index].doubleClick.confirm = $0 ? true : nil }
            ))
        } header: {
            Text(L("「開啟 app、網址或檔案」開啟的項目"))
        } footer: {
            footnote(L("按「儲存並連線」才會生效。"), more: L("""
            網址或檔案路徑：用選擇的 app 開啟，沒選 app 就用系統預設的。
            其他文字：當成啟動參數傳給選擇的 app。
            都留空：頻道和清單視窗開選台視窗，YouTube 視窗開影片頁面，其他視窗沒有作用。
            開啟的項目要按「儲存並連線」才會生效。
            """))
        }
    }
}
