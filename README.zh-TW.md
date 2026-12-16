# Porthole

放在 macOS 桌面上、長得像 widget 的小視窗，每個視窗播一樣東西：RTSP 攝影機（為 UniFi Protect 而做）、YouTube 直播或影片、幾個串流輪播，或任何網頁。視窗會貼齊 widget 的格線，可以置頂。

[English](README.md)

<img src="docs/window.png" width="344" alt="Porthole 視窗播放測試串流，角落顯示串流資訊">

> **現況：** 作者自己每天在用的個人專案。介面只有繁體中文。RTSP 播放在 UniFi Protect 攝影機上試用過，包括多畫質切換；其他廠牌的攝影機還沒試過。見[限制](#限制)。

## 功能

- **RTSP 攝影機**：內建的小型 client 播放（H.264、H.265，RTP 走 TCP）。貼上 UniFi Protect 的 `rtsps://` 網址會自動改用 `rtsp://`。
- **YouTube** 直播與影片：[yt-dlp](https://github.com/yt-dlp/yt-dlp) 找得到串流時用系統播放器播放，否則退回 YouTube 內嵌播放器。
- **頻道與清單**：給視窗一個 YouTube 頻道，它會播頻道正在直播的內容；給它一份清單（直接打，或 `.txt`／`.md` 檔），它會輪播。選台視窗用封面圖切換串流。
- **widget 外觀**：圓角無邊框，四種 widget 尺寸，貼齊 macOS 桌面 widget 用的同一套格線。
- **預設不打擾**：視窗預設靜音，看不到時自動暫停；螢幕關閉、鎖定或進入螢幕保護程式時，沒聲音的視窗一律暫停。YouTube 的解析度不會超過視窗需要的大小，攝影機有多種畫質時也只接夠用的那一路。
- **按住放大**：在視窗上按住滑鼠，視窗會暫時放大（每個視窗可選 4×2、6×3、8×4 或關閉），放開就復原。
- **啟動快**：結束時記下每個視窗最後的畫面，下次啟動連線期間先顯示它；YouTube 查到的串流網址會記到過期為止，不必每次重查。
- **UniFi Protect**：有 API 金鑰就能直接從主控台挑攝影機，門鈴響、偵測到人或車時，對應的視窗會放大或閃框。
- **選單列 app**：沒有 Dock 圖示。選單顯示每個視窗的狀態、內網與外網的總流量，以及 app 的 CPU、GPU、記憶體用量。

## 需求

- macOS 15 以上
- Xcode（含 Swift 6 以上），編譯用
- ffmpeg，只有測試串流的腳本需要

## 編譯與執行

沒有現成的下載檔，要自己編譯。

```sh
git clone <這個 repository>
cd porthole
Scripts/build-app.sh          # 產生 build/Porthole.app
Scripts/build-app.sh --run    # 編譯後換掉正在執行的那份並開啟
swift test                    # 單元測試
```

app 是 ad-hoc 簽章。第一次啟動會問要不要搬到「應用程式」資料夾。同時只會有一份在執行：再開一次會讓原本那份打開設定視窗。

攝影機視窗第一次連線時，macOS 會問是否允許存取區域網路上的裝置，要按允許。

## 設定視窗

從選單列圖示選「設定…」，或在視窗上按右鍵選「設定此視窗…」。

<img src="docs/settings.png" width="680" alt="設定視窗：左邊是視窗清單，右邊是選取視窗的名稱與網址">

側欄有「一般」和每個視窗。每個視窗有三頁：

| 頁面 | 內容 | 何時生效 |
| --- | --- | --- |
| 來源 | 名稱與網址 | 按「儲存並連線」 |
| 顯示 | 顯示或隱藏、尺寸、畫面填滿方式、視窗層級、所有桌面、串流資訊、音量 | 立刻 |
| 雙擊 | 雙擊視窗時要開什麼 | 按「儲存並連線」 |

### 網址可以填什麼

| 網址 | 結果 |
| --- | --- |
| `rtsp://…`，或 Protect 的 `rtsps://…:7441/…?enableSrtp` | 攝影機。Protect 的寫法會改成 `rtsp://…:7447/…`。 |
| 同一行寫幾個攝影機網址，用空格隔開 | 同一台攝影機的不同畫質。app 會量出各自的解析度，依視窗大小（含按住放大時）挑剛好蓋住視窗的那一路，切換時畫面不中斷。想更清楚可以在「顯示」頁把「攝影機畫質」改成「高一級」或「最高」。 |
| YouTube 影片或直播（`watch?v=`、`youtu.be/`、`/live/`、`@帳號/live`） | 那支影片。不是直播的影片會一直重播。 |
| YouTube 頻道（`youtube.com/@帳號`、`/channel/UC…`） | 頻道正在直播的全部串流；播其中一個，其他在選台視窗裡。需要 yt-dlp。 |
| 好幾行，一行一個網址 | 清單。以上各種可以混用，頻道也可以。網址後面的文字是名稱。 |
| `.txt` 或 `.md` 檔案的路徑 | 同樣的清單，從檔案讀。看得懂 Markdown 的項目符號和 `[名稱](網址)`，標題會略過。 |
| 其他 `https://` 網址 | 原樣顯示那個網頁。 |

頻道和清單視窗在目前的串流結束時自動換下一個，最後一個之後回到第一個；已經結束的直播會跳過。頻道的直播清單每 10 分鐘更新一次，並保存到下次啟動。

## 操作

- **移動**：拖曳視窗，會貼齊 widget 格線；按住 ⌘ 可以自由擺放。
- **暫停**：滑鼠在視窗上時，左上角出現圓形按鈕。再播放時直播會跳到最新的位置。暫停的視窗重開 app 後仍是暫停的，並顯示暫停當下的畫面。
- **音量**（YouTube）：右上角的喇叭可以靜音，滑鼠停在上面會展開滑桿。在視窗上滾動滾輪也能調音量。
- **雙擊**：頻道和清單視窗開選台視窗，YouTube 視窗開影片頁面；視窗有自己的雙擊動作時則執行那個動作。
- **右鍵**：這個視窗的其他所有功能。
- **選單列**：同樣的各視窗選單，加上全部暫停與全部恢復、暫時隱藏、設定、除錯訊息。

### 快捷鍵

在任何 app 裡都能用。預設如下，可以在設定的「一般」頁換成別的組合鍵、清除其中一個，或全部關掉：

| 預設按鍵 | 動作 |
| --- | --- |
| ⌃⌥⌘H | 暫時隱藏或顯示全部視窗 |
| ⌃⌥⌘C | 暫時隱藏或顯示攝影機視窗（例如分享螢幕前） |
| ⌃⌥⌘P | 全部暫停或恢復播放 |

組合鍵要包含 ⌘、⌥ 或 ⌃ 其中一個，F1–F20 可以單獨使用。和其他 app 撞到的組合鍵在設定頁會標出警告。暫時隱藏的視窗會停止播放，但不會被記住：重新啟動 app 後就回來。

### 多媒體鍵

鍵盤上的播放／暫停、下一首、上一首，會作用在開著聲音的那個視窗：播放／暫停會暫停或恢復它，上一首、下一首會在清單或頻道裡換台。這時控制中心的「正在播放」也會顯示它。所有視窗都靜音時，Porthole 不會攔這些鍵，留給其他 app 使用。Porthole 只在視窗開著聲音開始播放、被暫停或恢復、或收到多媒體鍵時告訴系統「正在播放」；串流自己換到下一個時不會，所以不會把按鍵從其他 app 搶回來。

### 時段

每個視窗可以設定只在某些星期、某段時間顯示或播放（設定的「顯示」頁）。時段外有兩種做法：

- **隱藏並停止**：視窗收起來，時段開始再出現。
- **暫停播放**：視窗留在畫面上。時段結束時，正在播的會暫停；時段開始時自動繼續。原本就是你暫停的，會維持暫停。時段外按播放也可以看，直到下一次時段結束才會再暫停。

結束時間早於開始時間時會跨過午夜，例如 22:00–07:00 是當晚到隔天早上。

### 用網址遙控

其他 app 或指令可以用 `porthole://` 網址控制視窗，例如在終端機執行 `open "porthole://zoom/大門"`，或在「捷徑」裡打開網址：

| 網址 | 動作 |
| --- | --- |
| `porthole://show/名稱`、`hide/名稱`、`toggle/名稱` | 顯示、隱藏、切換，和選單裡的一樣 |
| `porthole://pause/名稱`、`resume/名稱` | 暫停、恢復播放 |
| `porthole://zoom/名稱?size=8x4&seconds=15` | 暫時放大，時間到自動復原。尺寸可以是 `4x2`、`6x3`、`8x4`，預設用視窗的「按住放大」尺寸，時間預設 10 秒 |
| `porthole://unzoom/名稱`、`reconnect/名稱` | 提早復原、重新連線 |
| `porthole://cameras/hide`、`cameras/show`、`cameras/toggle` | 暫時隱藏或顯示攝影機視窗 |

名稱是視窗的名稱，中文要用網址編碼（`open` 會自動處理）；寫 `all` 或省略就是全部視窗。Home Assistant 可以透過 SSH 在這台 Mac 上執行 `open`，例如門鈴響時放大門口攝影機。

這些指令只能顯示、隱藏、暫停與放大，不能改網址或設定。網頁也能用連結觸發它們，但瀏覽器會先問你要不要打開 Porthole。

看不到的視窗（在別的桌面，或被完全蓋住）3 秒後會暫停，看得到時繼續；聲音開著的不會被暫停。視窗預設顯示在所有桌面，所以一直看得到；想讓它在切換桌面時暫停，把那個視窗的「顯示在所有桌面」關掉。

### UniFi Protect

在 UniFi 主控台建立 API 金鑰後，Porthole 可以直接和 Protect 溝通：

- **挑攝影機**：視窗「來源」頁的「從 Protect 加入攝影機…」會列出攝影機，選一台就填好高、中、低畫質網址；還沒開的畫質會順便打開。
- **事件提醒**：在「顯示」頁設定後，攝影機偵測到門鈴、人、車、動物、包裹或移動時，視窗會放大（照「按住放大」的尺寸，關閉時用 6×3）或閃框（預設紅色，可以換顏色）。視窗是依串流網址對應到攝影機，所以自己手動填網址的視窗也能用。

設定方式：在主控台的「設定 › Control Plane › Integrations」建立 API 金鑰（要用管理員帳號，金鑰只會顯示一次），再到 Porthole 設定的「一般」頁填入主控台位址和金鑰。事件透過主控台的 WebSocket 推送，網路恢復時會自動重連。

### 雙擊動作

可以讓視窗在雙擊時開你指定的東西：一個 app、用指定 app 開某個網址或檔案，或帶啟動參數開一個 app。Chrome、Edge、Brave、Vivaldi、Chromium 可以選 profile。macOS 不讓 app 讀其他 app 的資料，所以 profile 清單是在你於檔案視窗裡選了瀏覽器的 `Local State` 檔案之後讀一次；也可以直接填 profile 的資料夾名稱。

## YouTube 與 yt-dlp

Porthole 依序嘗試：

1. **系統播放器**：yt-dlp 查出串流網址，交給 AVPlayer 播放。資源佔用低，也沒有內嵌播放器的覆蓋層。
2. **YouTube 內嵌播放器**：沒有 yt-dlp，或查詢、播放一再失敗時。
3. **YouTube 頁面本身**：無法內嵌的網址。

YouTube 視窗找不到 yt-dlp 時，app 會從 yt-dlp 的 GitHub releases 下載官方獨立版到 `~/Library/Application Support/Porthole/bin/`，並且只在檔案和該版公布的 SHA-256 相符時才安裝。app 沒有自己的副本時，會用系統上已有的（Homebrew、`~/.local/bin`）。每天檢查一次更新。

用 yt-dlp 查串流不是 YouTube 支援的方式，YouTube 改版時可能失效；這時 app 會退回內嵌播放器，直到 yt-dlp 更新。

## 隱私與安全

- **攝影機串流沒有加密。** app 用的是一般的 RTSP，影像在網路上是明文，請只在信任的網路上使用。
- **串流網址**存在 `~/Library/Application Support/Porthole/streams.json`，只有你的帳號能讀。有攝影機的網址就能看攝影機，請比照處理這個檔案。Protect 的 API 金鑰也用同樣方式存在旁邊的 `protect.json`，它能打開主控台上的所有攝影機。Porthole 會接受主控台的自簽憑證，但只限主控台那個位址。其他設定在 app 一般的偏好設定裡。記錄檔（`logs/`）會寫到視窗名稱、影片標題和攝影機的主機位址，但不含完整網址，也只留在這台 Mac 上。
- app 自己會連的**網路位置**：你的攝影機；YouTube 與它的影片伺服器；`github.com`（yt-dlp 與它的更新）；YouTube 的 oEmbed 與圖片伺服器（標題與封面圖）。沒有任何遙測。

## 限制

- 介面只有繁體中文。
- 攝影機只在 UniFi Protect 上試用過，其他廠牌沒試過。
- 攝影機沒有聲音。
- YouTube 和網頁視窗不接收點擊（整個視窗都是拖曳把手），所以不能在裡面登入或操作頁面。
- 沒有編譯好、經過公證的發行版。
- 分享螢幕時不會自動隱藏攝影機。macOS 15 之後，分享螢幕用的 ScreenCaptureKit 不再理會視窗的「不分享」設定，也沒有公開的方法知道螢幕正在被分享，所以請在分享前按 ⌃⌥⌘C。

## 開發

```sh
swift build                   # debug 版：.build/debug/Porthole
swift test
```

在 app bundle 外執行的 debug 版，資料放在 `~/Library/Application Support/Porthole-dev`，偏好設定在 `Porthole` 這個 domain，和安裝好的 app 分開。

| 路徑 | 內容 |
| --- | --- |
| `Sources/GridSnap` | widget 格線：尺寸、位置、貼齊。不含 UI。 |
| `Sources/RTSPKit` | RTSP client：RTSP、SDP、H.264 與 H.265 的 RTP 解封裝。不含 UI。 |
| `Sources/StreamSource` | 解析網址與清單，決定接下來播什麼。不含 UI。 |
| `Sources/Porthole` | app 本體：視窗（AppKit）、設定（SwiftUI）、yt-dlp、選單列。 |
| `Sources/rtsp-probe` | 命令列工具，檢查串流能否接收與解碼。 |

三個函式庫有單元測試。設計筆記與進度在 [PLAN.md](PLAN.md)。

### 沒有攝影機時的測試串流

```sh
Scripts/test-stream.py                     # 彩色測試圖，rtsp://127.0.0.1:8554/test
Scripts/test-stream.py --codec h265
Scripts/test-stream.py --input clip.mp4    # 循環播放某個檔案的前 20 秒
Scripts/test-stream.py --port 8555         # 第二條串流，給第二個視窗用
```

需要 ffmpeg，只接受本機連線。

### 除錯

- 選單的「除錯訊息」顯示每個視窗的連線過程、編碼、解析度、幀率與位元率。用 `--debug` 啟動會直接開啟它。
- 同樣的記錄也寫在 `~/Library/Application Support/Porthole/logs/`（最多兩個 1 MB 的檔案，只有你的帳號能讀），除錯視窗的「記錄檔」按鈕會在 Finder 打開。
- app 上次沒有正常結束時，選單會出現「⚠︎ 上次異常結束…」，可以打開 macOS 的當機報告（如果有）和結束前的記錄。回報問題時附上這兩個檔案最有幫助。
- `PORTHOLE_URL` 可以在單次執行時蓋過已儲存的網址，多個用逗號分隔。
- `swift run rtsp-probe 'rtsp://host:7447/alias' 5` 會印出編碼、解析度，以及 5 秒內解出幾個影格。

### 圖示

```sh
swift Scripts/make-icon.swift logo.jpeg          # app 圖示 → Resources/AppIcon.icns
swift Scripts/make-tray-icon.swift tray.jpeg     # 選單列圖示 → Resources/TrayIcon*.png
```

生圖用的 prompt 在 [logo-prompt.md](logo-prompt.md) 和 [tray-icon-prompt.md](tray-icon-prompt.md)。

## 授權

MIT，見 [LICENSE](LICENSE)。
