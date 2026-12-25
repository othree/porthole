import StreamSource
import SwiftUI

// A window's Source page: its name, its addresses, and picking a Protect camera.
extension SettingsView {
    func source(index: Int, id: UUID) -> some View {
        Form {
            Section {
                LabeledContent(L("名稱")) {
                    HStack(spacing: 10) {
                        TextField(L("名稱"), text: $model.items[index].name, prompt: Text(L("客廳")))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        if model.canNameFromURL(id) {
                            Button(L("用標題命名")) { model.nameFromURL(for: id) }
                                .help(L("把名稱換成 YouTube 上的影片標題或頻道名稱；之後換網址時名稱會跟著更新"))
                        }
                    }
                }
            }
            let lines = StreamPlan.lines(in: model.items[index].url)
            Section {
                AddressEditor(
                    text: $model.items[index].url,
                    invalidLines: Set(lines.filter { $0.kind == .invalid }.map(\.number))
                )
                .frame(height: 110)
                addressSummary(lines)
                HStack(spacing: 8) {
                    Button(L("選擇清單檔案…")) { model.chooseListFile(for: id) }
                    Button(L("從 Protect 加入攝影機…")) { model.openProtectPicker(for: id) }
                        .disabled(!model.protectReady)
                        .help(model.protectReady ? L("列出 Protect 的攝影機，挑一台自動填好網址") : L("先在「一般 › 連線」填好 UniFi Protect 的主機和 API 金鑰"))
                }
            } header: {
                Text(L("網址"))
            } footer: {
                footnote(L("填攝影機、YouTube、網頁或圖片的網址，一行一個。名稱和網址要按「儲存並連線」才會生效。"), more: L("""
                攝影機：Protect 的 RTSPS 網址。rtsps://…:7441 會自動改用 rtsp://…:7447。同一台的高、中、低畫質網址寫在同一行、用空格隔開，會依視窗大小自動挑選。
                YouTube：影片、直播或頻道（youtube.com/@帳號）的網址。頻道會列出它所有的直播。
                網頁：任何 https:// 網址。
                圖片：以 .jpg、.png、.gif 等結尾的網址，或本機圖片的路徑（例如 ~/Pictures/地圖.png）。其他網址如果回傳的是圖片，也會當成圖片。填資料夾的路徑會輪播裡面的圖片。
                清單：一行一個網址，以上各種可以混用，網址後空一格可以寫名稱。太長的行不會折行，往右捲動來看。也可以填 .txt 或 .md 清單檔案的路徑。播完自動換下一個，雙擊視窗可以選台。
                """))
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { model.protectPickerFor == id },
            set: { if !$0 { model.protectPickerFor = nil } }
        )) {
            protectPicker
        }
    }

    private var protectPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("從 Protect 加入攝影機"))
                .font(.headline)
            List(model.protectCameras) { camera in
                HStack(spacing: 8) {
                    Image(systemName: "video")
                        .accessibilityHidden(true)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    Text(camera.title)
                    if !camera.isConnected {
                        Text(L("離線"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("加入")) { model.pick(camera) }
                        .disabled(model.protectBusy)
                }
                .padding(.vertical, 2)
            }
            .frame(height: 240)
            if let note = model.protectPickerNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            caption(L("會填入這台攝影機的高、中、低畫質網址，依視窗大小自動挑選。還沒開的畫質會順便在 Protect 裡打開。"))
            HStack {
                Spacer()
                Button(L("取消")) { model.protectPickerFor = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
