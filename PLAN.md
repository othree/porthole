# Porthole 規劃書

> Porthole 是暫定名稱。一個 macOS 原生 app：把 UniFi Protect 攝影機的即時畫面放在一個可置頂、可貼齊 widget 格線的小視窗裡。

- 規劃日期：2026-12-15
- 開發環境：macOS 27.2、Xcode 27.2、Swift 6.4（已確認本機有裝）
- 目標攝影機：UniFi Protect G6 180

## 1. 需求與對應做法

| # | 需求 | 做法 |
|---|---|---|
| 1 | 收 UniFi Protect 串流 | 使用者貼上 RTSP 網址，app 內建 RTSP client，交給系統硬體解碼 |
| 2 | 小視窗，可開多個 | 每個視窗一個無邊框 `NSPanel`，各接自己的 RTSP 網址，外觀比照桌面 widget |
| 3 | 視窗可在最上層 | 每個視窗的層級可切換：置頂／一般／桌面層 |
| 4 | sticky 位置、格線貼齊 | 拖曳時顯示格線並磁吸，位置依螢幕記憶，跨 Space 固定顯示 |
| 5 | 選單列圖示 | app 不佔 Dock；選單列圖示管理所有視窗 |
| 6 | 圖示與生圖 prompt | `logo-prompt.md`、`tray-icon-prompt.md`，另有兩支轉檔腳本 |
| 7 | 雙擊動作 | 每個視窗可設定雙擊時用哪個 app 開哪個網址、檔案，或帶參數啟動 |
| 8 | YouTube 直播 | 網址是 YouTube 時改用內嵌播放器（`WKWebView`）；其他 https 網址當網頁顯示 |

## 2. 關鍵決策

### 2.1 串流來源：使用者貼上的 RTSP 網址

- 在 Protect 的攝影機設定開啟 RTSPS，複製網址貼進 app。
- Protect 給的是 `rtsps://{console}:7441/{alias}?enableSrtp`。app 自動改寫成未加密的 `rtsp://{console}:7447/{alias}`（同一個 alias，換協定與連接埠）。直接貼 `rtsp://` 網址則原樣使用。
- 網址裡的 alias 等同密碼，所以不寫進一般設定，另外存在只有使用者本人能讀的檔案（`streams.json`，權限 600）。原本存在鑰匙圈，但鑰匙圈的授權綁在程式簽章上，ad-hoc 簽章每次重新編譯都會變，導致一再詢問授權；要留在鑰匙圈就得改用固定的簽章憑證。
- 不經過 Home Assistant，也不使用 Protect 的 API key。早期版本做過用 API key 自動取得網址，2026-12-15 依需求移除。

### 2.2 播放引擎：自寫 RTSP client + `AVSampleBufferDisplayLayer`

AVFoundation 不支援 RTSP，所以要自己處理。選擇自寫而不是嵌 VLCKit：

- 零第三方依賴，app 體積小。
- 壓縮影格直接丟給 `AVSampleBufferDisplayLayer`，由系統做硬體解碼，CPU 佔用低。這個 app 會整天開著，這點最重要。
- 延遲可壓在一秒內。

範圍刻意縮小，只做需要的部分：

- 傳輸：未加密的 RTSP（連接埠 7447），RTP 走 TCP interleaved（同一條連線），用 `Network.framework`。
- 編碼：H.264 與 H.265 都要支援。有人回報 Protect 的 medium 畫質是 HEVC，所以不能只做 H.264。
- 聲音：第一版不做，靜音。
- 加密：串流本身不加密，影像在區域網路上是明文，只適合在自家網路內使用。好處是不用處理 TLS 與 SRTP，client 更簡單。

備案：如果 G6 180 的串流有自寫 client 處理不了的狀況，播放引擎藏在 `StreamEngine` protocol 後面，可以換成 VLCKit 而不動其他部分。

### 2.3 視窗

- `NSPanel`，`borderless` + `nonactivatingPanel`：點它不會搶走目前 app 的焦點。
- 層級三選一，在右鍵選單切換：
  - 置頂（`.floating`）：預設，蓋在一般視窗之上。
  - 一般：跟普通視窗一樣會被蓋住。
  - 桌面層：貼在桌面上、所有視窗之下，行為最像真的 widget。
- `collectionBehavior` 設為 `canJoinAllSpaces` + `stationary` + `fullScreenAuxiliary`：每個 Space 都看得到，全螢幕 app 上方也能顯示。
- 畫面比例從串流本身讀取，不寫死。G6 180 是廣角機種，實際比例接上後才知道。
- 畫面填充兩種模式：填滿裁切（預設，像 widget）、完整顯示（留黑邊）。

### 2.4 格線貼齊與 sticky 位置

Apple 的 HIG 沒有公布 Mac 的 widget 尺寸，也沒提格線。數字是 2026-12-15 在 macOS 27.2 上，從桌面真實 widget 的視窗位置量出來的：

- widget 視窗以 180pt 為格距排列，第一格離可用區域邊緣 8pt。
- 可見的 widget 在視窗內再內縮 8pt，圓角約 22pt。
- 可用區域是整個螢幕扣掉選單列；Dock 不算在內。
- 四個角落各自起算。螢幕寬高不是 180 的倍數時，左右（或上下）兩邊起算的格線不會重合。

公式（Apple 的 iPad 尺寸表符合同一個公式）：跨 n 格的邊長 = n × U + (n − 1) × G，Mac 上 U = 164、G = 16。

| 尺寸 | 寬 | 高 |
|---|---|---|
| S | 164 | 164 |
| M | 344 | 164 |
| L | 344 | 344 |
| XL | 704 | 344 |

貼齊行為：

- 自己處理拖曳（不用系統的拖曳），才能在拖曳過程中即時磁吸。
- 視窗中心在螢幕的哪一半，就用那個角落起算的格線。
- 拖曳時顯示半透明格線，放開後消失。
- 距離格線 14pt 內吸附；按住 ⌘ 拖曳可暫時關閉吸附，也可以在選單裡整個關掉。

sticky 位置：

- 位置以「螢幕 UUID + 最近的螢幕角落 + 相對偏移」儲存。換解析度或改視窗尺寸時，視窗仍貼著同一個角落。
- 監聽螢幕配置變化（外接螢幕插拔），螢幕回來時還原到原位；原螢幕不在時放到主螢幕。

### 2.5 多視窗

- 設定裡是一份視窗清單，每個視窗有自己的名稱、RTSP 網址、層級、尺寸、填滿方式和位置。
- 每個視窗有獨立的連線與解碼，互不影響。
- 新視窗自動放到右上角往下第一個沒被其他視窗佔用的格子。

### 2.6 YouTube 與網頁

- YouTube 不提供 RTSP，所以不走 RTSP client。有兩種播放方式，依序嘗試：
  1. 用 yt-dlp 查出 HLS 串流網址，交給 `AVPlayer`。資源佔用低，但不是官方途徑，YouTube 改版時會失效，所以 app 會自動更新 yt-dlp（自己安裝的副本用 `--update`，Homebrew 的用 `brew upgrade`）。
  2. 在視窗裡放一個 `WKWebView` 載入 YouTube 的內嵌播放器。這是官方允許的嵌入方式，當作 yt-dlp 不存在或失敗時的退路。
- yt-dlp 查詢時優先選 720p 以下的 HLS；一般影片常常沒有影音合一的串流，視窗本來就靜音，所以改選只有影像的 H.264 串流。
- 串流網址幾小時後過期，播放失敗時重新查詢；連續失敗兩次就退回內嵌播放器。
- 找不到 yt-dlp 時自動下載官方版本到 app 自己的資料夾，裝好後 YouTube 視窗自動改用系統播放器。
- 播放的是含所有畫質與聲音的 HLS 總清單，上限設在 720p。音量每個視窗各自記憶，預設靜音；內嵌播放器則透過 YouTube 的 IFrame API 設定音量。
- 靜音自動播放、隱藏控制列。填滿模式下把 16:9 的播放器放大到蓋滿視窗再裁切。
- 內嵌頁面要有一個網頁位址當來源，YouTube 才肯播，所以用 `https://porthole.local/` 當頁面的 base URL。
- 視窗不把點擊傳給網頁，拖曳、雙擊、右鍵的行為和攝影機視窗一致。
- 不是 YouTube 的 `http(s)` 網址原樣載入，可以拿來放 Home Assistant 的儀表板之類的頁面。

### 2.7 雙擊動作

- 每個視窗存一個 app 路徑（可空）和一段文字（可空）。
- 文字是帶 scheme 的網址或存在的檔案路徑時，用該 app（或系統預設 app）開啟；否則當成命令列參數，另開一份 app 傳入。
- Chrome 系列瀏覽器可以指定 profile：從瀏覽器的 `Local State` 檔讀出 profile 清單，開啟時傳 `--profile-directory=<資料夾>` 和網址。

### 2.8 其他行為

- 設定視窗（SwiftUI）：左邊視窗清單，右邊名稱與 RTSP 網址。
- 選單列圖示：每個視窗一個子選單，加上新增視窗、貼齊開關、登入時啟動、設定、除錯訊息、結束。視窗右鍵選單是同一組指令。
- 斷線自動重連，間隔遞增（1 秒起，上限 30 秒）；視窗顯示連線狀態。
- 螢幕睡眠時停止串流，喚醒時重連。
- 開機自動啟動（`SMAppService`）。
- 需要「區域網路」權限，Info.plist 有 `NSLocalNetworkUsageDescription`。
- 除錯訊息視窗：每個視窗的連線過程與即時的編碼、解析度、幀率、流量。

## 3. 專案結構

```
porthole/
├── PLAN.md
├── README.md
├── logo-prompt.md
├── Package.swift
├── tray-icon-prompt.md
├── Resources/                 # Info.plist、AppIcon.icns
├── Scripts/
│   ├── build-app.sh           # 編譯並打包成 build/Porthole.app
│   ├── make-icon.swift        # 方形圖片 → app 圖示
│   └── make-tray-icon.swift   # 黑白圖片 → 選單列圖示
├── Sources/
│   ├── StreamSource/          # 判斷網址是 RTSP、YouTube 還是一般網頁
│   ├── Porthole/              # app：視窗、選單列、設定畫面、除錯視窗
│   ├── RTSPKit/               # RTSP 連線、RTP 拆包、轉成 CMSampleBuffer
│   ├── GridSnap/              # 格線與貼齊的純幾何計算
│   └── rtsp-probe/            # 命令列工具：不開視窗，測試串流能否接收與解碼
└── Tests/
```

用 Swift Package 而不是 `.xcodeproj`：可以完全從命令列編譯，Xcode 也能直接開 `Package.swift`。app bundle 由 `Scripts/build-app.sh` 組出來。

三個函式庫都不依賴 UI，有單元測試。

- 最低系統版本：macOS 15。
- UI：視窗與拖曳用 AppKit，設定畫面用 SwiftUI。
- 發佈：自用，ad-hoc 簽章，不上 App Store。

## 4. 進度（2026-12-15）

| 項目 | 狀態 |
|---|---|
| 視窗外殼、多視窗、格線貼齊 | 已實作，日常使用中。格線計算有單元測試 |
| 攝影機（RTSP） | 已實作。用 ffmpeg 產生的 H.264／H.265 測試串流驗證過，也在 UniFi Protect 攝影機上試用過（含多畫質切換）。聲音只記錄格式，不播放 |
| YouTube | 已實作。yt-dlp 自動安裝（比對官方 SHA-256）、系統播放器播放直播與影片、退回內嵌播放器都實測過；每日自動更新與串流網址過期後重新查詢未實測 |
| 頻道與清單 | 已實作。頻道直播清單、清單檔案、混合清單、播完換下一個、清單快取實測過。「接下來播哪個」的判斷有單元測試 |
| 暫停 | 已實作。暫停／恢復到最新位置、重啟後維持暫停與海報圖實測過；看不到時自動暫停未實測（需要切換桌面） |
| 音量 | 已實作。視窗內的控制項外觀確認過；滑鼠操作、滾輪、實際聲音未實測 |
| 選台視窗、雙擊動作 | 已實作。選台視窗外觀確認過；雙擊、執行前確認、Chrome profile 清單未實測 |
| 設定視窗 | 已實作。「一般」與各視窗三頁的外觀確認過；開關切換後的效果未實測 |
| 選單列 | 已實作。流量（內網／外網、24 小時估算）與資源用量的數字實測過；選單項目的點擊未實測 |
| 安裝、單一執行個體 | 已實作。第二個執行個體自動結束實測過；搬到「應用程式」後登入時啟動是否跟著搬未確認 |
| 圖示 | app 圖示與選單列圖示都完成 |

「未實測」指沒有用自動方式驗證過、需要手動操作的部分，不代表有問題。

## 4.1 程式結構

- `Sources/StreamSource`：解析網址與清單（`StreamSource`、`StreamPlan`），以及清單輪播與暫停恢復的判斷（`StreamRotation`、`StreamChoice`）。不依賴 UI，有單元測試。
- `Sources/Porthole/PlayerWindow*.swift`：一個視窗的控制器，依職責分成幾個檔案——主檔（狀態、開關、雙擊）、`+Streams`（頻道與清單）、`+Playback`（播放）、`+Pause`、`+Sound`、`+Status`、`+Layout`。畫面元件在 `VideoView.swift`。
- `Sources/Porthole/Support.swift`：資料夾位置與測試用開關。`--debug` 和 `PORTHOLE_URL` 正式版也有；其他開關只在測試版（debug build）有作用。

還沒驗證的事：

1. 真的 G6 180 串流能否播放，以及各畫質的編碼、解析度、比例。可先用 `rtsp-probe` 測。
2. `rtsp://{console}:7447/{alias}` 的改寫規則在這台主機上是否成立（7447 連接埠已確認有開）。

## 5. 第一版不做

- 攝影機的聲音。RTSP client 目前只收影像；除錯訊息會列出攝影機提供的聲音格式，之後要做時有依據。YouTube 有聲音，可調音量。
- 回放、事件通知、PTZ 控制

## 6. 參考資料

- [go2rtc](https://github.com/AlexxIT/go2rtc)（`rtspx://` 的處理方式）
- [Apple HIG：Widgets](https://developer.apple.com/design/human-interface-guidelines/widgets)
