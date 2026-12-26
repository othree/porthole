# Porthole 程式碼審查紀錄

已處理完的審查意見，新的在前。進行中的審查見 [REVIEW.md](REVIEW.md)。

---

## 第 10 輪（已於 `37f9bd8` 處理）

處理結果：第 1 到 5 項全部修正。補充：

- **第 1 項**：Homebrew 安裝的 yt-dlp 也有同樣問題（`brew upgrade` 沒有新版時一樣回傳成功），改為比較更新前後的版本。以假的 yt-dlp 實測：已是最新版時失敗的查詢不再重做；舊版會下載並換成新版。
- **第 2 項**：實測目前的 widget 視窗透明度都是 1，沒有遇到描述的情況；檢查照加，作為預防。
- **第 3、4、5 項**：依程式碼確認後修正，沒有逐一在畫面上重現。

本輪審查涵蓋 `6f74d2b..e43078c`（含分層重構後結構檢視與 `python3 Scripts/l10n.py check`：655 keys, 0 problems）。未發現高優先崩潰或安全性問題，結構拆分乾淨，剩餘為中／低優先細節：

### 中優先

#### 1. `YTDLP.updateManaged()` 在已是最新版時仍遞增 `updates` 並回傳 `true`，造成多餘重試與重連
- **位置**：[YTDLP.swift](Sources/Porthole/Services/YTDLP.swift#L73-L88)、[YTDLP.swift](Sources/Porthole/Services/YTDLP.swift#L206-L208)、[YTDLP.swift](Sources/Porthole/Services/YTDLP.swift#L273-L283)
- **問題**：當本機 `yt-dlp` 版本已符合最新版（`Self.isCurrent(current, latest: latest)` 為 `true`）時，`updateManaged()` 仍呼叫 `updateEnded(0)`，把 `updates` 加 1 並回傳 `true`。這導致：
  - `streamURL(for:)` 查詢失敗（例如影片已下架）觸發自動更新後，即使根本沒有換新版本，仍會拿同一支 `yt-dlp` 重查一次。
  - `updateIfDue()` 每 24 小時都會發出 `YTDLP.didChange`，讓處於內嵌播放器 fallback 的視窗無謂重連。
- **修法**：區分「已是最新（無變更）」與「已更新到新版」：只有實際下載替換新檔時才遞增 `updates`、觸發 `streamURL` 重試與發送 `YTDLP.didChange`；手動按「立即更新」仍將「已是最新」視為成功。

#### 2. `WidgetGrid.framesOnDesktop()` 未過濾透明度為 0 的隱藏視窗
- **位置**：[WidgetGrid.swift](Sources/Porthole/Player/WidgetGrid.swift#L58-L74)
- **問題**：使用 `[.optionAll]` 枚舉 `com.apple.notificationcenterui` 在桌面層的視窗時，未檢查 `(window[kCGWindowAlpha] as? Double ?? 1) > 0`。因為 `GridSpec.measured` 要求相同 pitch 佔所有收集到視窗數的嚴格過半（`count * 2 > widgets.count`），若 Notification Center 在同層留有隱藏或淡出的輔助視窗，可能稀釋比例導致量測回傳 `nil`。
- **修法**：在 `framesOnDesktop()` 的 `guard` 補上 `(window[kCGWindowAlpha] as? Double ?? 1) > 0`。

---

### 低優先與小細節

#### 3. `PlayerWindow.addressChanged()` 在單張圖片與輪播間切換時未更新暫停按鈕
- **位置**：[PlayerWindow+Streams.swift](Sources/Porthole/Player/PlayerWindow+Streams.swift#L99-L135)
- **問題**：將單張圖片網址加上第二張變成輪播（或從輪播刪到剩一張）時，`isSlideshow` 與 `canPause` 會改變，但 `addressChanged()` 只呼叫 `scheduleSlide()`、未呼叫 `updatePauseButton()`，暫停按鈕不會即時顯示或隱藏。
- **修法**：在 `scheduleSlide()` 旁補上 `updatePauseButton()`。

#### 4. `StreamPickerWindow` 還原 `lastFrame` 時未檢查該螢幕是否仍連接
- **位置**：[StreamPicker.swift](Sources/Porthole/Player/StreamPicker.swift#L193-L197)
- **問題**：若在外接螢幕關閉選台視窗、拔除外接螢幕後再開啟，`window.setFrame(lastFrame, display: false)` 可能把視窗放進不可見區域。
- **修法**：還原前檢查 `NSScreen.screens.contains { $0.visibleFrame.intersects(lastFrame) }`，否則改用 `window.center()`。

#### 5. 其他微調
- **`WidgetGrid.measure()` 在滑鼠按住時略過後未重排**（[WidgetGrid.swift](Sources/Porthole/Player/WidgetGrid.swift#L43)）：若 2 秒複查剛好碰到使用者按住滑鼠拖曳，目前會直接 `return` 等到下一次 60 秒計時器；可順手排 2 秒後再檢查一次。
- **`YTDLP.download` 建立 `bin/` 資料夾權限**（[YTDLP.swift](Sources/Porthole/Services/YTDLP.swift#L370)）：可比照其他目錄補上 `attributes: [.posixPermissions: 0o700]`。

---

## 第 9 輪：穩定性與效能（已於 `95943ea` 處理）

處理結果：第 1、3、4、6 項修正，第 2 項部分修正並補上兩個相關問題。其他：

- **第 2 項**：`place(_:)` 改在 `queue` 上執行，不再擋住 `URLSession` 的回呼。查詢執行緒仍會等更新完成：它們需要更新的結果，數量最多等於 YouTube 視窗數。另外修正兩個審查沒提到的問題：`installIfMissing()` 和 `install()` 在主執行緒上搶同一把 `updateLock`，更新期間可能卡住整個 app，改用另一把只短暫持有的 `stateLock`；等待中的視窗在別人更新完後其實沒有重試，現在會重試。
- **第 5 項**：未修改。實測一次 SHA-256 加 `stat` 約 27 微秒，單純 `stat` 約 1 微秒。快取會讓畫面在圖片下載完成或資料夾出現後仍顯示舊的結果。
- **第 7 項**：未修改。實測 200 個封包的影格組合約 15.1 微秒，先保留容量後約 14.3 微秒。
- **第 8 項**：未修改。實測 10 個視窗時線性掃描 0.064 微秒，用字典索引 0.069 微秒，沒有比較快。

驗證：`swift test` 全部通過。以更新後才能用的假 yt-dlp 實測，三個同時失敗的視窗在一次更新後都重試成功；清單標題查到並存檔；選台視窗關閉後釋放，可再次開啟。睡眠喚醒和安裝時的等待沒有實測。

本輪聚焦於 24/7 長時間執行的**穩定性**（休眠喚醒、併發鎖競爭、請求風暴、資源釋放）與**效能**（背景計時器喚醒、主執行緒 I/O、記憶體與熱路徑配置）。

### 穩定性（Stability）

#### 1. `ProtectClient` 喚醒後未主動重連，睡眠恢復後可能漏接事件長達 45 秒以上（高～中）
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L221-L223)、[Protect.swift](Sources/Porthole/Protect.swift#L395-L446)
- **問題**：`AppDelegate` 在 `NSWorkspace.didWakeNotification` 會主動重連 `HomeAssistantLink`，但沒有通知 `ProtectClient`。Mac 休眠期間 Protect 主控台的 WebSocket TCP 連線常已半開失效，需等到下一次 45 秒 `pingTimer` 觸發且 `sendPing` 逾時後才會偵測斷線並重連，這段期間門鈴／人車偵測事件都會漏接。
- **修法**：在 `NSWorkspace.didWakeNotification` 一併呼叫 `ProtectClient.shared.networkChanged()`（或新增 `didWake()`，在 `account.isSet && !refused` 時立刻重連）。

#### 2. `YTDLP.streamURL` 在多視窗同時失敗時會讓多條 GCD 執行緒阻塞於 `updateLock`（中）
- **位置**：[YTDLP.swift](Sources/Porthole/YTDLP.swift#L68-L83)、[YTDLP.swift](Sources/Porthole/YTDLP.swift#L233-L264)、[YTDLP.swift](Sources/Porthole/YTDLP.swift#L349-L355)
- **問題**：`queue` 為併發佇列，當多個 YouTube 視窗因網路瞬斷或 YouTube 異常同時失敗時，所有失敗的查詢執行緒都會卡在 `updateLock.lock()` 上等待第一個執行 `updateNow()`（`yt-dlp --update` 最長 180 秒，`brew upgrade yt-dlp` 最長 600 秒）；同時 `place(_:)` 也在 `URLSession` 的完成回呼執行緒上搶同一把 `updateLock`，可能阻塞 `URLSession` 共用佇列。
- **修法**：更新改用非阻塞狀態旗標（例如正在更新時記住等待中的回呼，更新完成後統一觸發重試），避免讓多條執行緒同步睡在 `NSLock` 上；`place(_:)` 替換檔案改在 `queue` 上執行，不阻塞 `URLSession` 回呼執行緒。

#### 3. `PlayerWindow.fetchTitles` 對清單內無名稱的 YouTube 項目無上限併發請求，且缺少去重與批次寫入（中）
- **位置**：[PlayerWindow+Streams.swift](Sources/Porthole/PlayerWindow+Streams.swift#L272-L290)
- **問題**：
  - 若清單檔有數十筆未命名 YouTube 網址，`fetchTitles` 會瞬間同時建立數十個 `Task` 並發呼叫 `URLSession.shared.data(from:)`。
  - 沒有記錄「查詢中（in-flight）」集合：每次 `rebuildChoices()`（例如頻道每 10 分鐘更新、或清單更新）都會對尚未查到或失敗的網址再重發一次整批請求。
  - 每查回一筆標題就在主執行緒覆寫整個 `Preferences.streamTitles` 字典到 `UserDefaults`。
- **修法**：加入 `fetchingTitles: Set<String>` 避免重複查詢、限制同時查詢數（例如一次 2–4 筆），並將 `Preferences.streamTitles` 寫入改為合併或防抖儲存。

---

### 效能（Performance）

#### 4. 多個背景常駐計時器未設 `tolerance`，且 Reduce Motion 下選單 `badgeTimer` 仍每 0.3 秒重繪（中）
- **位置**：[PlayerWindow+Recovery.swift](Sources/Porthole/PlayerWindow+Recovery.swift#L160)、[Protect.swift](Sources/Porthole/Protect.swift#L439)、[PlayerWindow+Streams.swift](Sources/Porthole/PlayerWindow+Streams.swift#L118)、[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L593-L601)
- **問題**：
  - 每個播放中的 YouTube 視窗都有一個 5 秒 `stallTimer`（未設 `tolerance`）、`ProtectClient` 有 45 秒 `pingTimer`（未設 `tolerance`）、清單視窗有 10 分鐘 `listTimer`（未設 `tolerance`），無法讓 macOS 進行 Timer Coalescing 節電。
  - 選單開啟時的 `badgeTimer` 每 0.3 秒跑一次波形動畫；當系統開啟 Reduce Motion 時波形已固定靜止，仍以 3.3 Hz 重建所有視窗的 `NSImage` symbol。
- **修法**：為 `stallTimer`（`1.0`）、`pingTimer`（`5.0`）、`listTimer`（`30.0`）補上 `tolerance`；Reduce Motion 開啟時將 `badgeTimer` 間隔放寬至 1–2 秒。

#### 5. `SettingsView` 重繪時仍在主執行緒反覆執行 `StreamPlan.parse`、SHA256 與磁碟 `stat()`（中）
- **位置**：[SettingsView.swift](Sources/Porthole/SettingsView.swift#L259-L298)、[SettingsView.swift](Sources/Porthole/SettingsView.swift#L956-L970)
- **問題**：在設定視窗任何欄位輸入文字時，SwiftUI 重繪側邊欄與詳細頁：
  - 側邊欄每列呼叫 `symbol(for:)` → `StreamPlan.parse(item.url)`，對本機路徑呼叫 `FileManager.fileExists`（主執行緒磁碟 `stat`）。
  - 「顯示」頁重繪時呼叫 `showsWebImage(id)` 與 `showsSlideshow(id)` → 重跑 `StreamPlan.parse`、對每個網頁網址做 SHA256 雜湊並 `FileManager.fileExists`。
- **修法**：在 `SettingsModel` 依 `(id, url)` 快取 `symbol`、`showsWebImage` 與 `showsSlideshow`，只在該視窗網址變動時重算。

#### 6. `StreamPickerWindow` 關閉後仍常駐所有縮圖視圖樹在記憶體中（低～中）
- **位置**：[StreamPicker.swift](Sources/Porthole/StreamPicker.swift#L118-L130)、[StreamPicker.swift](Sources/Porthole/StreamPicker.swift#L154-L179)
- **問題**：`StreamPickerWindow` 設為 `isReleasedWhenClosed = false` 且關閉時只做 `orderOut(nil)`，若頻道有 40–60 個直播，`AsyncImage` 下載解碼的縮圖與整個 `NSHostingController` 視圖樹會長期常駐在記憶體中，即使使用者不再開啟選台視窗。
- **修法**：可在視窗關閉時釋放 `window`（下次 `show` 再重建），或於 `windowWillClose` 回收已開啟的 `NSHostingController`。

#### 7. `Depacketizer` 處理 H.264/H.265 切片（FU-A / FU）時頻繁重新配置陣列（低）
- **位置**：[Depacketizer.swift](Sources/RTSPKit/Depacketizer.swift#L156)、[Depacketizer.swift](Sources/RTSPKit/Depacketizer.swift#L182)
- **問題**：高畫質攝影機幾乎每個影格都由數十個 FU-A / FU 封包組成，目前每次新建 `fragment` 都從 1–2 bytes 起跳並動態倍增拷貝，造成高頻 heap reallocation。
- **修法**：建立 `fragment` 時先 `reserveCapacity(max(payload.count * 4, 4096))`（或沿用上一幀大小作上限預估），減少配置與拷貝次數。

#### 8. `SettingsStore.window(_:)` 每次存取線性掃描 `windows` 陣列（低）
- **位置**：[Settings.swift](Sources/Porthole/Settings.swift#L213-L215)、[PlayerWindow.swift](Sources/Porthole/PlayerWindow.swift#L206-L208)
- **問題**：`PlayerWindowController.config` 是高頻 computed property，每次存取都線性掃描 `windows.first { $0.id == id }`。視窗數少時影響極小，但維護 `private var indexByID: [UUID: Int]` 即可零成本改為 O(1)。

---

## 第 8 輪：安全性與強健性（已於 `9261455` 處理）

處理結果：第 1、2、5、7 項修正。其他：

- **第 3 項**：帳號裡的 `"` 和 `\` 改為跳脫，`control` 裡的空白改為編碼成 `%20`，不拒絕。伺服器給的 `realm`、`nonce`、`opaque` 維持原樣送回：解析時沒有還原跳脫，再跳脫一次反而會不符。
- **第 4 項**：未修改。`case .open` 傳出的不是以 `/` 開頭的完整路徑，就是以 scheme 開頭的網址，不會以 `-` 開頭；`profile` 是使用者自己在設定裡填的。
- **第 6 項**：未修改。`max(5, min(timeout / 2, 25))` 遇到 `NaN`、負數或 0 都得到 5 秒，已實際執行確認。
- **第 8 項**：`packetID` 和 `disconnect` 逾時已修正；前者每條連線只用一次，實際上不會溢位。`online` 節流未加：只有 Home Assistant 啟動時會送，重送一次的成本很低。
- **第 9 項**：未修改，同第 7 輪。`1.5 × keepAlive` 的延遲只發生在網路中斷、broker 收不到關閉的情況；行程結束時系統會立刻關閉連線，以假的 broker 測試也是如此。

驗證：`swift test` 全部通過。以假的主控台實測導向：未加限制的 `URLSession` 會把金鑰帶到另一台主機，修正後另一台主機沒有收到請求。無止盡的圖片在 50 MB 停止，MJPEG 立即拒絕，正常圖片與 YouTube 播放正常。

本輪針對網路協定實作（`RTSPKit`、`MQTTKit`、`Protect`）、外部行程與下載（`YTDLP`、`DoubleClickAction`、`Installer`、`Uninstaller`）、圖片載入（`StillImage`）及本機資料保護進行專項盤點。

### 安全性（Security）

#### 1. `ProtectClient` 未攔截 HTTP 重新導向，可能將 `X-API-KEY` 外洩至其他主機或降級至 HTTP（高）
- **位置**：[Protect.swift](Sources/Porthole/Protect.swift#L227)、[Protect.swift](Sources/Porthole/Protect.swift#L503-L543)
- **問題**：`ProtectClient` 未實作 `URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`。`URLSession` 預設自動跟隨 3xx 導向並沿用原請求的 `X-API-KEY` 標頭；若主控台或反向代理回傳跨主機或 `http://` 導向，API 金鑰可能外洩。
- **修法**：實作 `willPerformHTTPRedirection`，只放行同主機且為 `https` 的導向，其餘以 `completionHandler(nil)` 拒絕。

#### 2. `StillImage.loadImage` 缺少下載大小上限，可能因無窮串流或超大回應耗盡記憶體（高）
- **位置**：[StillImage.swift](Sources/Porthole/StillImage.swift#L347-L391)
- **問題**：`PictureProbe` 已有 50 MB 上限，但正式下載圖片的 `loadImage(_:)`（所有 `.jpg`/`.png`/`.gif`/`.webp` 網址與後續定時更新）使用 `URLSession.shared.dataTask(with:)`，完全沒有位元組上限。遇到偽裝成 `.jpg` 的 MJPEG 無窮串流或異常大檔時，會持續把資料塞入記憶體直到行程被系統終止。
- **修法**：改用帶大小上限的 `URLSessionDataDelegate`（例如共用 50 MB 上限，超過即 `dataTask.cancel()`）。

#### 3. `RTSPAuthenticator` Digest 標頭未跳脫 `"` / `\`，`RTSPClient.resolve` 未過濾空白字元（中）
- **位置**：[Authentication.swift](Sources/RTSPKit/Authentication.swift#L63-L75)、[RTSPClient.swift](Sources/RTSPKit/RTSPClient.swift#L284-L295)
- **問題**：
  - `Authentication.swift` 直接將 `username`、`realm`、`nonce`、`opaque` 插入雙引號內，若含 `"` 或 `\` 會破壞 `Authorization` 標頭格式或注入額外欄位。
  - `RTSPClient.resolve` 目前僅在送出時過濾 `\r\n`，若伺服器回傳的 `a=control:` 含有空白，會破壞 `SETUP <url> RTSP/1.0` 請求列。
- **修法**：過濾或跳脫 `Authorization` 引號欄位內的 `"` 與 `\`；`resolve` 拒絕含空白或控制字元的 `control`。

#### 4. `DoubleClickAction` 傳遞 `profile` 與檔案路徑給瀏覽器時缺少分隔與驗證（低～中）
- **位置**：[DoubleClickAction.swift](Sources/Porthole/DoubleClickAction.swift#L119-L131)
- **問題**：手動輸入的 `profile` 未檢查 `/`、`..` 或控制字元；`case .open(let url)` 附加檔案路徑或網址時未先加 `--`，若檔名以 `-` 開頭會被瀏覽器解讀為旗標。
- **修法**：驗證 `profile` 不含 `/` 與 `..`；`case .open` 前補上 `"--"`。

#### 5. `YTDLP.tag(inReleasePage:)` 未驗證重導向來源主機與 tag 字元（低～中）
- **位置**：[YTDLP.swift](Sources/Porthole/YTDLP.swift#L364-L377)
- **問題**：`tag(inReleasePage:)` 僅檢查 `pathComponents` 倒數第二段為 `"tag"`，未確認 `url.scheme == "https"`、`url.host == "github.com"`，也未排除 `..` 等特殊路徑段。
- **修法**：檢查 `https` 與 `github.com`（或 GitHub 官方網域），並限制 tag 僅包含英數字、`.`、`-`、`_`。

---

### 強健性（Robustness & Reliability）

#### 6. `RTSPClient.sendSetup` 未過濾 `NaN`／非正數的 `sessionTimeout`（中）
- **位置**：[RTSPClient.swift](Sources/RTSPKit/RTSPClient.swift#L254-L257)、[RTSPClient.swift](Sources/RTSPKit/RTSPClient.swift#L332)
- **問題**：伺服器若回傳 `Session: id;timeout=nan` 或負數，`TimeInterval(...)` 會成功解析出 `NaN` 或負值。
- **修法**：補上 `seconds.isFinite && seconds > 0` 檢查。

#### 7. `YTDLP.run` 讀取子行程 stdout／stderr 沒有大小上限（中）
- **位置**：[YTDLP.swift](Sources/Porthole/YTDLP.swift#L461-L470)
- **問題**：`readDataToEndOfFile()` 會把子行程（`yt-dlp` 或 `brew upgrade yt-dlp`）的全部輸出讀進記憶體；若工具異常進入輸出迴圈，可能佔用大量記憶體。
- **修法**：分塊讀取並加上合理上限（例如 2–4 MB），超限時截斷或中止子行程。

#### 8. `MQTTClient` 與 `HomeAssistantLink` 的邊界保護（中）
- **位置**：[MQTTClient.swift](Sources/MQTTKit/MQTTClient.swift#L63-L66)、[MQTTClient.swift](Sources/MQTTKit/MQTTClient.swift#L74-L87)、[HomeAssistant.swift](Sources/Porthole/HomeAssistant.swift#L376-L387)
- **問題**：
  - `MQTTClient.subscribe` 的 `packetID += 1` 達 `UInt16.max` 會溢位崩潰（改為 `packetID = packetID == .max ? 1 : packetID + 1` 符合 MQTT 不可為 0 的規範）。
  - `MQTTClient.disconnect` 依賴 `NWConnection.send` 的完成回呼來呼叫 `connection.cancel()`，在斷網或黑洞網路下可能遲遲未結束；建議加上短逾時（例如 2 秒）強制 `cancel()`。
  - `HomeAssistantLink.received` 每次收到 `homeassistant/status` = `"online"` 都立即重發所有視窗的 discovery + state，若 broker 頻繁重送沒有節流保護。

#### 9. 正常結束 app 時未主動向 MQTT broker 送出 `offline`（低）
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L58-L82)
- **問題**：`applicationShouldTerminate` 目前仰賴 TCP 中斷由 broker 觸發 LWT（可能延遲至 `1.5 × keepAlive` 秒）；可在結束的 `DispatchGroup` 中一併呼叫 `HomeAssistantLink` 送出 `offline` + `DISCONNECT`，讓 Home Assistant 立刻更新為離線。

---

### 正面確認（已做到位之處）

- **憑證與檔案權限**：`AddressFile`、`ProtectAccountFile`、`HomeAssistantAccountFile`、`ImageCache`、`Poster` 皆走 `PrivateFile`（資料夾 `0700`、檔案 `0600`、原子替換）；`LogFile` 亦為 `0700` / `0600`。
- **防機密外洩**：日誌與拖放拒絕訊息皆只記錄視窗名稱與 host，不記錄完整串流網址、API 金鑰或 MQTT 密碼。
- **二進位驗證**：`YTDLP.install` 先抓官方 release tag，再驗證 `SHA2-256SUMS` 並以原子替換部署。
- **協定解析邊界**：`MQTTParser` 的 Remaining Length（4 bytes / 1 MB 上限）與 `PUBLISH` topic/payload 長度檢查、`Depacketizer` 的 16 MB 單幀上限、`RTSPStreamParser` 的標頭（64 KB）與 body（1 MB）上限皆無越界風險。

---

## 第 7 輪（已於 `7f95d81` 處理）

處理結果：第 1、2、3、5、6 項與前兩個小細節依建議修正。以下兩項做法不同：

- **第 4 項**：不停止重試，改為每 5 分鐘一次。會向 Home Assistant 查帳號的 broker，在 Home Assistant 啟動期間可能拒絕所有人，停掉就不會自己恢復。
- **結束時送 `offline`**：未修改。行程結束時連線隨即關閉，沒有收到 `DISCONNECT` 的 broker 會送出遺囑訊息（`offline`）。

同時自行審查，另外修正：

- **沒有訂閱權限時每 2 秒重連一次**：broker 先接受連線、再拒絕訂閱，每次連上都把等待時間重設為 2 秒，還會重新送出所有實體。
- **持續放大的視窗讓被蓋住的視窗不會暫停**：「看不到時暫停」在有視窗放大時一律略過，這原本是給短暫放大用的；從選單或 Home Assistant 放大可以一直維持。

驗證：`swift test` 全部通過；以假的 broker 實測第 2、3、6 項與訂閱被拒的重試。第 1、5 項、被蓋住視窗的暫停和更換連接埠未實測。

本輪審查涵蓋 `519c8dc..b38f77b`：**聲音淡入淡出**、**Home Assistant MQTT 整合（`MQTTKit` 與 `HomeAssistantLink`）**、**設定頁分頁與重整**、**放大時解除靜音與選單放大／恢復**（`python3 Scripts/l10n.py check`：650 keys, 0 problems）。

### 高優先（行為失效／狀態錯誤）

#### 1. 關閉「聲音淡入淡出」後，`VolumeFader.isPausing` 會在暫停時卡在 `true`
- **位置**：[VolumeFader.swift](Sources/Porthole/VolumeFader.swift#L20-L28)、[PlayerWindow+Sound.swift](Sources/Porthole/PlayerWindow+Sound.swift#L100-L102)
- **問題**：`fade(_:to:pausing:done:)` 在檢查 `guard Preferences.fadeSound, abs(start - target) > 0.001` 之前就把 `isPausing = pausing` 設成 `true`。當淡入淡出關閉（或音量已為 0）而提早 `return` 時，`isPausing` 不會重設，後續 `fadeSound` 遇到 `if fader.isPausing { return }` 會靜默略過所有音量與靜音變更，直到下一次 `fader.cancel()`。
- **修法**：將 `isPausing = pausing` 移到 `guard` 之後。

#### 2. `porthole://unmute` 與 Home Assistant 解除靜音會把「放大中發聲」的視窗反而靜音
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1116-L1125)、[PlayerWindow+Sound.swift](Sources/Porthole/PlayerWindow+Sound.swift#L44-L47)
- **問題**：`case .unmute` 第 1119 行檢查的是 `$0.config.muted` 而非 `$0.isMuted`。當視窗原本靜音（`config.muted == true`）但因放大而正在發聲（`heardWhileLarge == true`）時，`porthole://unmute/<名稱>`、`porthole://unmute/all` 或 Home Assistant 送出 `mute: OFF` 會呼叫 `toggleMute()`，命中第 44 行 `if heardWhileLarge, config.muted { setHeardWhileLarge(false) }`，反而把視窗靜音。
- **修法**：第 1119 行改用 `$0.isMuted`（與第 1115 行 `case .mute` 保持一致）。

#### 3. Home Assistant 將「放大中發聲」的視窗音量調到 0% 不會靜音
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1161-L1164)
- **問題**：當視窗原本 `config.muted == true` 且因放大正在發聲（`heardWhileLarge == true`）時，Home Assistant 把音量滑桿拉到 `< 3%`，`updateWindow` 只寫 `$0.muted = true`（與 `old.muted` 相同），不會呼叫 `setHeardWhileLarge(false)`，視窗會繼續發聲。
- **修法**：`volume < 0.03` 時改呼叫 `player.setMuted(true)`。

---

### 中優先（可靠性與安全性）

#### 4. `HomeAssistantLink` 在帳密錯誤或無權限時仍無限重試
- **位置**：[HomeAssistant.swift](Sources/Porthole/HomeAssistant.swift#L379-L391)
- **問題**：收到 `.refused`（帳號密碼不對）、`.notAllowed`（沒有訂閱權限）或 `.notMQTT` 時，`didEnd` 仍每 2→4→…→60 秒持續重試，可能洗爆 broker 記錄或觸發 fail2ban 封鎖。
- **修法**：比照 `ProtectClient`，對 `.refused`、`.notAllowed`（與 `.notMQTT`）停止自動重試，等修改設定或手動重連再試。

#### 5. 解除安裝未等 `HomeAssistantLink.withdraw()` 送完封包就結束行程
- **位置**：[Uninstaller.swift](Sources/Porthole/Uninstaller.swift#L88-L103)、[HomeAssistant.swift](Sources/Porthole/HomeAssistant.swift#L289-L301)
- **問題**：`withdraw()` 的保留空訊息與 `DISCONNECT` 是透過 `NWConnection` 非同步送出，`Uninstaller` 沒有等 `completion` 就直接 `exit(0)`，可能在封包送出前就終止行程，讓 Home Assistant 殘留孤立實體。
- **修法**：在 `Uninstaller` 等待 `withdraw` 的 `completion`（加上 1–1.5 秒逾時保護）後再結束。

#### 6. `MQTTClient` 僅使用明文 TCP，輸入 `mqtts://` 或 8883 埠會明文送出帳密或失敗
- **位置**：[MQTTClient.swift](Sources/MQTTKit/MQTTClient.swift#L40)、[HomeAssistant.swift](Sources/Porthole/HomeAssistant.swift#L28-L39)
- **問題**：`HomeAssistantAccount.endpoint` 接受 `mqtts://` 與自訂連接埠，但 `MQTTClient` 寫死 `using: .tcp`。若使用者填入 `mqtts://broker:8883`，會走明文 TCP 並在 CONNECT 封包送出明文帳密（或被 TLS broker 拒絕）。
- **修法**：對 `mqtts://`（或 8883 埠）啟用 `.tls`，或於 `endpoint` 明確拒絕 `mqtts://` 並提示不支援 TLS。

---

### 小細節與整理

- **已放大中切換「放大時解除靜音」不會立刻生效**（[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1105-L1108)）：`updateWindow` 未檢查 `old.unmuteWhenLarge != new.unmuteWhenLarge`，若視窗正處於放大狀態，需縮回再放大才會套用。
- **只變更 MQTT 連接埠時不會先撤回舊 broker 的實體**（[HomeAssistant.swift](Sources/Porthole/HomeAssistant.swift#L270)）：`new.endpoint?.host != account.endpoint?.host` 建議一併比對 `port`。
- **正常結束 app 時未主動送出 MQTT `offline`**（[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L58-L82)）：目前仰賴 TCP 中斷由 broker 觸發 LWT（可能延遲）；可在 `applicationShouldTerminate` 的 `DispatchGroup` 一併呼叫 `HomeAssistantLink` 送出 `offline` + `DISCONNECT`，讓 Home Assistant 立即顯示離線。

---

## 第 6 輪（全部已於 `ec61042` 修正）

驗證：`swift test` 全部通過、`python3 Scripts/l10n.py check`：608 keys, 0 problems。第 1 項（切回「跟隨系統」立即生效）與第 3 項（空群組標題與佔位框之間的高亮）需要實際操作，尚未以滑鼠實測。同一 commit 也把空群組的佔位列改成較大的虛線框。

本輪審查涵蓋 `e9d2903..519c8dc`（v0.2.1）：**語言切換與精簡選單**、**效能優化覆核**、**側邊欄拖曳分組重構**、**設定視窗記住位置**（`python3 Scripts/l10n.py check`：607 keys, 0 problems）。未發現高優先崩潰或安全性問題，以下為中優先與小細節整理。

#### 中優先（狀態／效能細節）

##### 1. 語言切回「跟隨系統」不會立即生效
- **位置**：[Localization.swift](Sources/Porthole/Localization.swift#L48-L70)
- **問題**：若 app 啟動時曾指定語言（例如 English，`AppleLanguages` 為 `["en"]`），`Bundle.main` 在整個行程期間會鎖定在 `en.lproj`。之後在設定頁把語言切回「跟隨系統」時，`AppLanguage.bundle(for: .system)` 回傳 `.main`，導致選單和設定頁仍維持舊語言，直到重新啟動才恢復，與下方說明「選單和設定立刻換成新的語言」不符。
- **修法**：`.system` 時透過 `CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)` 取得系統偏好語言，再用 `Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences:)` 找出對應的 `.lproj` bundle。

##### 2. `mouseMonitor` 在全 app 每次放開左鍵都觸發 `SettingsModel.objectWillChange`
- **位置**：[SettingsView.swift](Sources/Porthole/SettingsView.swift#L477-L490)
- **問題**：`dragLifted` 是 `@Published`，每次賦值都會無條件發送 `objectWillChange`（即使原本已是 `nil`）。設定視窗開過一次後 `mouseMonitor` 會常駐整個 app 生命週期，之後在任何視窗（包含影片視窗與音量滑桿）放開左鍵，`dragLifted = nil` 都會觸發 `SettingsView` 重繪。
- **修法**：加上 `if dragLifted != nil { dragLifted = nil }`，並在 `pressedRow == nil && dragLifted == nil` 時提前 `return event`。

##### 3. 拖曳視窗從空群組標題移到「把視窗拖到這裡」時，群組高亮會消失
- **位置**：[SettingsView.swift](Sources/Porthole/SettingsView.swift#L88-L92)、[SettingsView.swift](Sources/Porthole/SettingsView.swift#L918)、[SettingsView.swift](Sources/Porthole/SettingsView.swift#L928)
- **問題**：`groupHeader` 和空群組佔位列都使用 `row: nil`。拖曳指標從空群組標題移入佔位列時，佔位列的 `dropEntered` 先設 `dropTarget(group: G, row: nil)`，接著標題的 `dropExited` 比對 `row == nil && group == G` 成立而將 `dropTarget` 清為 `nil`，導致高亮消失。
- **修法**：將 `DropTarget.row` 改為三態 enum（例如 `.row(UUID)`、`.header`、`.empty`），區分標題列與空群組佔位列。

---

#### 小細節與整理

- **切換語言按「重新啟動」未檢查未儲存修改**（[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L103-L110)）：若其他視窗頁面有未儲存的名稱或網址修改，在一般頁按「重新啟動」會直接結束並丟棄修改，可在 `hasUnsavedChanges` 時先提醒。
- **`showWebAddress` 在主執行緒多解碼一次圖片**（[StillImage.swift](Sources/Porthole/StillImage.swift#L228)）：`where NSImage(data: data) != nil` 會在主執行緒完整解碼一次，接著 `showImage` 又在背景縮圖解碼；可改用 `CGImageSourceCreateWithData` 檢查 `CGImageSourceGetCount > 0`（或直接交由背景解碼判斷）。
- **`ResourceUsage` 仍查詢已不再顯示的 `systemGPU`**（[ResourceUsage.swift](Sources/Porthole/ResourceUsage.swift#L89-L94)）：`2b88c03` 移除整機 GPU 顯示後，`PerformanceStatistics` 查詢與 `systemGPU` 欄位已無使用處，可順手精簡。
- **註解位置錯置**（[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L92)）：`/// Quits, closing any sheet first...` 留在 `redrawSettings()` 上方，應移回 `quit(_:)` 上方。
- **切換語言後的初始資源字樣**（[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L48)）：`resourceTitle` 啟動時固定成 `L("CPU：測量中…")`，若切換語言後立刻開選單，前 0.7 秒會短暫顯示舊語言字樣（可改為 `String?`，未採樣時才取 `L("CPU：測量中…")`）。

---

## 第 5 輪（全部已於 `dd18c68` 修正）

驗證：`swift test` 全部通過（新增 `droppingKeepsFolderNamesAndLeavesAFolderAlone`）、`python3 Scripts/l10n.py check` 無問題；第 2 項以兩個 YouTube 視窗實測 `porthole://mute` 對讓出聲音的視窗會靜音，不會搶回聲音。

本輪審查涵蓋 `a5b9543` 之後的 14 個 commit：**圖片輪播（資料夾與清單）**、**清除快取與解除安裝**、**拖放連結／檔案新增視窗**、**單一發聲改為暫時讓出聲音**、**視窗群組（每組只播一個／只有一個發聲與側邊欄拖曳分組）**，以及第 4 輪安全修正的整合狀態（`python3 Scripts/l10n.py check`：606 keys, 0 problems）。

#### 高優先（行為失效／狀態錯誤）

##### 1. 視窗移出或移入群組時，若 `heard` 未變，讓出聲音狀態不會套用到視窗
- **位置**：[SoundFocus.swift](Sources/Porthole/SoundFocus.swift#L141-L155)、[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1066-L1084)
- **問題**：`SoundFocus.refresh()` 只在 `next != heard` 時才呼叫 `all.forEach { $0.soundFocusChanged() }`，且 `AppDelegate.updateWindow` 沒有處理 `old.group != new.group`。這會導致兩種永久不同步（即使每秒計時器也無法修復，因為 `next` 一直等於 `heard`）：
  - **移出**：群組 1（`oneSound = true`）有 A（發聲）與 B（已讓出聲音、實際靜音）。將 B 移到 `oneSound = false` 的群組 2（或移至無群組且一般選項關閉單一發聲），`next` 仍是 `[G1: A]`，B 不會收到 `soundFocusChanged()`，持續無聲且喇叭圖示維持淡化。
  - **移入**：B 原本在 `oneSound = false` 的群組中發聲，將 B 移入已有 A 發聲（且順序在 B 前面）的 `oneSound = true` 群組 1，`next` 仍是 `[G1: A]`，B 不會被靜音，導致同群組內 A 與 B 同時發聲。
- **修法**：在 `SoundFocus` 一併記錄上次讓出聲音的視窗集合（例如 `private var yielded: Set<UUID> = []`），計算 `nextYielded` 後只要 `next != heard || nextYielded != yielded` 就通知受影響視窗（或全部視窗）呼叫 `soundFocusChanged()`。

##### 2. `porthole://mute` 對已讓出聲音的視窗執行時，反而會搶回聲音而非靜音
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1034-L1035)、[PlayerWindow+Sound.swift](Sources/Porthole/PlayerWindow+Sound.swift#L20-L30)
- **問題**：
  ```swift
  case .mute:
      targets.filter { !$0.config.muted }.forEach { $0.toggleMute() }
  ```
  當目標視窗未靜音但已讓出聲音（`hasYieldedSound == true`）時，`toggleMute()` 會走「要回聲音」（`SoundFocus.shared.take(self)`）而不是把 `muted` 設為 `true`。因此 `porthole://mute/<名稱>` 會讓該視窗突然出聲；執行 `porthole://mute/all` 時，若先處理到已讓出的視窗，甚至可能讓兩個視窗互相搶聲音而沒靜音。
- **修法**：比照選單第 867–871 行的做法，直接設定 `settings.update(id) { $0.muted = true }` 再呼叫 `soundSettingsChanged()`（或在 `PlayerWindowController` 提供明確的 `setMuted(_:)`）。

##### 3. 「全部暫停」與 `porthole://pause` 會把排程暫停中的視窗誤啟動播放
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L805-L807)、[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L893-L908)、[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1013-L1015)、[PlayerWindow+Pause.swift](Sources/Porthole/PlayerWindow+Pause.swift#L36-L45)
- **問題**：`playingWindows` 與 `porthole://pause` 只過濾 `!userPaused`，未排除 `schedulePaused`。當視窗處於排程暫停中（`schedulePaused == true && !userPaused`）時，按下「全部暫停」或執行 `porthole://pause/<名稱>` 會呼叫 `togglePause()`，命中第 36 行「播放時段外，手動繼續播放」，反而讓該視窗開始播放。另外選單第 806 行也只看 `player.userPaused`，排程暫停中會顯示「暫停」而非「播放」。
- **修法**：`playingWindows` 與 `case .pause` 補上 `!$0.schedulePaused`；選單第 806 行改用 `player.userPaused || player.schedulePaused ? L("播放") : L("暫停")`。

##### 4. Protect 主控台憑證變更後，設定頁看不到「儲存並連線」按鈕，無法接受新憑證
- **位置**：[Protect.swift](Sources/Porthole/Protect.swift#L217-L220)、[Protect.swift](Sources/Porthole/Protect.swift#L509-L511)、[SettingsModel+Protect.swift](Sources/Porthole/SettingsModel+Protect.swift#L5-L7)、[SettingsView.swift](Sources/Porthole/SettingsView.swift#L1176-L1180)
- **問題**：主控台憑證變更時，`ProtectClient` 會顯示錯誤訊息「…再按『儲存並連線』接受新的憑證」，但 `SettingsView` 只在 `model.protectAccountChanged` 為 `true` 時顯示「儲存並連線」，否則顯示「重新連線」（呼叫 `restart()`，不會清除 `certificateMismatch` 與舊指紋）。由於主機與金鑰本身沒有變動，`protectAccountChanged` 恆為 `false`，使用者無法透過介面接受新憑證。
- **修法**：將 `ProtectClient.certificateMismatch` 改為 `private(set)`，並在 `SettingsModel.protectAccountChanged`（或按鈕顯示條件）納入 `ProtectClient.shared.certificateMismatch`。

---

#### 中優先（時序／生命週期／邊界行為）

##### 5. 啟動時 `SoundFocus` 回呼在 `syncWindows()` 之後才設定，開機第一秒不會套用群組與單一發聲規則
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L165)、[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L181-L186)
- **問題**：`syncWindows()` 與視窗啟動時會呼叫 `SoundFocus.shared.refresh()`，但此時 `SoundFocus.shared.windows`、`enabled`、`groups` 尚未註冊（仍是預設空值），要等到 1 秒後的計時器才首次生效，導致開機瞬間同群組多個視窗會先一起連線與出聲。
- **修法**：將第 181–186 行的 `SoundFocus.shared` 設定移到第 165 行 `syncWindows()` 之前。

##### 6. 更改「輪播間隔」不會重設現有的計時器
- **位置**：[AppDelegate.swift](Sources/Porthole/AppDelegate.swift#L1066-L1084)、[Slideshow.swift](Sources/Porthole/Slideshow.swift#L42-L49)
- **問題**：在「顯示」頁將輪播間隔從較長（例如 1 小時）改為較短（例如 5 秒）時，`updateWindow` 沒有檢查 `old.slideInterval != new.slideInterval`，必須等到舊計時器到期後新間隔才會生效。
- **修法**：在 `updateWindow` 補上 `if old.slideInterval != new.slideInterval { player.scheduleSlide() }`。

##### 7. `putAway()` 未停止 `slideTimer`
- **位置**：[PlayerWindow.swift](Sources/Porthole/PlayerWindow.swift#L328-L345)
- **問題**：隱藏或暫時收起輪播視窗時，`putAway()` 清掉了 `imageTimer`、`listTimer`、`infoTimer`，但漏了 `slideTimer`，視窗隱藏期間計時器仍會持續觸發並重排。
- **修法**：在 `putAway()` 補上 `slideTimer?.invalidate(); slideTimer = nil`。

##### 8. 拖放項目到已填資料夾或清單檔案的網址欄會組成無效清單；資料夾名稱含 `.` 會被截斷
- **位置**：[Dropping.swift](Sources/Porthole/Dropping.swift#L32-L33)、[Dropping.swift](Sources/Porthole/Dropping.swift#L43-L76)、[Dropping.swift](Sources/Porthole/Dropping.swift#L89-L98)
- **問題**：
  - 當網址欄原本只有一行資料夾路徑或 `.txt`/`.md` 清單檔案路徑時，再拖放圖片或連結進去，`listForm()` 只會轉換單張圖片路徑，原本的資料夾／清單檔案路徑會原樣留在第一行，與新加入的第二行組成無效清單。
  - 單獨拖放名稱含有 `.` 的資料夾（例如 `photos.2026`）時，`name(of:)` 呼叫 `deletingPathExtension()` 會把 `.2026` 當成副檔名切掉。
- **修法**：`appending` 偵測到既有單行是 `.file`（資料夾或清單檔案）時可拒絕附加並回報；`name(of:)` 針對資料夾直接回傳 `url.lastPathComponent`。

##### 9. `MediaKeys` 未排除排程暫停中的視窗
- **處理說明**：改用既有的 `isPaused`（`userPaused || autoPaused || schedulePaused`）。自動暫停的視窗都沒有聲音，本來就不會拿到多媒體鍵，結果與建議相同。
- **位置**：[MediaKeys.swift](Sources/Porthole/MediaKeys.swift#L49-L57)
- **問題**：`MediaKeys.update()` 只檢查 `userPaused` 而未檢查 `schedulePaused`。若視窗處於排程暫停中且 `hasSound && !isSilent`，`MediaKeys` 會把該視窗回報為 `.playing` 並佔用系統多媒體鍵。
- **修法**：將 `MediaKeys` 中的 `userPaused` 判斷改為 `userPaused || schedulePaused`。

---

#### 小細節與整理

- **新增群組可能產生重複預設名稱**（[SettingsView.swift](Sources/Porthole/SettingsView.swift#L141-L147)）：`addGroup()` 以 `store.groups.count + 1` 命名，刪除「群組 1」後再新增會出現兩個「群組 2」；可比照 `SettingsStore.unusedName` 避開既有群組名稱。
- **編輯群組名稱時每次按鍵都觸發 `SoundFocus.shared.refresh()`**（[SettingsView.swift](Sources/Porthole/SettingsView.swift#L163-L173)）：只有 `onePlaying`、`oneSound` 異動才需要呼叫 `groupsChanged()`。
- **`Preferences.soundOrder` 缺少長度上限**（[SoundFocus.swift](Sources/Porthole/SoundFocus.swift#L62-L66)）：`playOrder` 已限制 `prefix(100)`，`soundOrder` 可比照加上上限，避免長期增刪視窗累積無效 UUID。
- **無副檔名的網路圖片清單不會自動輪播**（[Slideshow.swift](Sources/Porthole/Slideshow.swift#L36-L39)）：`isSlideshow` 只檢查 `case .image = current.source`，若清單裡是經 `PictureProbe` 辨識的無副檔名圖片網址（`.web` 且 `stillImage != nil`），不會啟動輪播；可比照 `StillImage.swift#L259` 的 `shownPicture` 判斷。
- **無障礙小細節**：[SettingsView.swift](Sources/Porthole/SettingsView.swift#L1115) 刪除群組按鈕在群組未命名時會唸成「刪除群組「」」，建議改用 `group.name.isEmpty ? L("未命名群組") : group.name`；[SettingsView.swift](Sources/Porthole/SettingsView.swift#L1586) 雙擊開啟的 app 圖示可補 `.accessibilityHidden(true)`。

---

#### 安全性、隱私與多語系檢查

- **解除安裝與清除快取**（[Uninstaller.swift](Sources/Porthole/Uninstaller.swift)）：以 `Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName` 區分正式版與開發版資料，shell 參數有適當引號無注入風險；`prepareForUninstall()` 與 `LogFile.stop()` 順序正確，不會在刪檔後寫回記錄檔。
- **隱私**：新功能（拖放、輪播、群組、解除安裝）均未記錄完整串流網址或 API 金鑰（`Dropped.label` 僅保留檔名或 host）。
- **多語系**：`python3 Scripts/l10n.py check` 通過（606 keys, 0 problems）。

---

## 第 4 輪（已於 `7e4339c`、`55e4481`、`a5b9543` 修正）

第 4 輪的功能、無障礙、安全性與可靠性項目皆已於 `7e4339c`、`55e4481`、`a5b9543` 修正完成：

- **功能修正**：`L(_:_:)` 改檢查 `!args.isEmpty` 並由 `l10n.py` 檢查孤立 `%`、排程「暫停播放」模式以 `playedOutsideTimes` 避免 15 秒內被重新暫停、`PictureProbe` 改三態結果並限制 50 MB 上限與 `PrivateFile` 寫入、滑鼠手勢在隱藏／關閉／鎖屏時統一由 `cancelMouse()` 清理、排程暫停按鈕圖示修正、圖片視窗選單列狀態、`porthole://unmute` 過濾無聲音視窗
- **無障礙**：`AddressEditor` VoiceOver 標籤、`StreamPicker` 選取狀態／鍵盤焦點框／隱藏佔位圖示、視窗靜音與暫停按鈕明確動作標籤且淡出後設 `isHidden = true`、選單列 `waveform` 遵守 Reduce Motion、`protectPicker` 圖示隱藏與快捷鍵清除鈕對比提升
- **安全性與可靠性**：Protect 強制 HTTPS 與憑證 TOFU 釘選（僅 UI 恢復路徑見下方第 4 項）、`Poster` 改用 `PrivateFile` 並於啟動收緊舊檔權限、`RTSPClient` 標頭過濾 `\r\n`／握手逾時檢查 `state != .playing`／清理未回應的 `OPTIONS`、`Depacketizer` 單幀 16 MB 上限、`Installer.offer()` 改用 `replaceItemAt`
