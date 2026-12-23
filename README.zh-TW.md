# Porthole

放在 Mac 桌面上的小視窗，外觀跟小工具一樣。每個視窗可以顯示攝影機、YouTube、輪播圖片或網頁。

[English](README.md) · [日本語](README.ja.md) · 開發者請看 [DEVELOPMENT.md](DEVELOPMENT.md)

<img src="docs/windows.png" width="700" alt="桌面上四個 Porthole 視窗：兩個攝影機（其中一個顯示串流資訊）、一個顯示暫停按鈕和音量的 YouTube 影片，以及一個輪播圖片">

<sub>影片：*Big Buck Bunny*，© Blender Foundation，CC BY 3.0。</sub>

## 功能

- **攝影機**：UniFi Protect 和其他 RTSP 攝影機（H.264、H.265）。
- **YouTube**：影片、直播，或一個頻道正在播的所有直播。
- **圖片和網頁**：單張圖片、整個資料夾輪播，或網頁。
- **清單**：以上各種放在同一個視窗，輪流播放。
- **小工具外觀**：四種小工具尺寸，會貼齊桌面小工具的格線。
- **不打擾**：預設靜音，看不到時自動暫停，同時只有一個視窗有聲音。
- **選單列 app**：Dock 上沒有圖示。

介面有英文、日文和繁體中文。預設跟著 Mac 的語言，也可以在「一般 › App」另外選。

## 安裝

需要 macOS 15 以上。

1. 從[最新的發行版](https://github.com/othree/porthole/releases/latest)下載 `Porthole-<版本>.zip`，解壓縮。
2. 把 `Porthole.app` 搬到「應用程式」並打開。
3. 因為沒有經過 Apple 公證，第一次會被擋下。打開「系統設定 › 隱私權與安全性」，按「強制打開」。
4. 攝影機視窗第一次連線時，允許存取區域網路。

想自己編譯的話，請看 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 新增視窗

**最快的方法**：把連結、圖片或資料夾拖到選單列的 Porthole 圖示上。

**或是**：從選單列圖示打開「設定…」，按 **+**，填入網址，再按「儲存並連線」。

<img src="docs/settings-source.png" width="560" alt="設定的「來源」頁：視窗的名稱和網址">

| 填入 | 結果 |
| --- | --- |
| UniFi Protect 的 `rtsps://…:7441/…` | 攝影機。同一台的高、中、低畫質網址寫在同一行，會依視窗大小挑合適的那個。 |
| YouTube 影片或直播網址 | 那支影片 |
| YouTube 頻道（`youtube.com/@名稱`） | 它的直播；雙擊視窗可以選台 |
| 圖片的網址或路徑 | 那張圖片 |
| 資料夾 | 輪播圖片 |
| 好幾行網址 | 清單，輪流播放 |
| 其他 `https://` 網址 | 網頁 |

在「一般 › 連線」填好 UniFi Protect 的 API 金鑰後，「從 Protect 加入攝影機…」可以自動填好攝影機的網址。

## 使用

- **拖曳**視窗來移動，會貼齊格線；按住 ⌘ 可以自由擺放。
- **滑鼠移到視窗上**，會出現暫停按鈕和音量。
- **按右鍵**，可以找到這個視窗的其他功能。
- **選單列圖示**列出所有視窗，也有全部暫停和設定。

<img src="docs/menu.png" width="440" alt="選單列的選單：網路和資源用量、視窗清單、全部暫停、暫時隱藏視窗和設定">

### 顯示

<img src="docs/settings-display.png" width="560" alt="「顯示」頁：尺寸、填滿方式、視窗層級、桌面、串流資訊和攝影機畫質">

可以設定尺寸、填滿或完整顯示、置頂或放在桌面層、出現在哪些桌面，以及攝影機畫質。往下還有「時段」（只在指定時間顯示或播放）和「Protect 事件」（攝影機偵測到人、車或門鈴時放大或閃框）。

### 滑鼠

<img src="docs/settings-mouse.png" width="560" alt="「滑鼠」頁：單擊、雙擊和長按要做什麼">

選擇單擊、雙擊和長按要做什麼：暫停、開關聲音、下一個串流、重新連線、按住時放大、按住時聽聲音，或開啟 app、網址。

### 聲音

同時只有一個視窗有聲音：最後播放或開聲音的那個。其他視窗暫時安靜，等它停下來就拿回聲音。你自己按的靜音會維持靜音。鍵盤上的播放／暫停、下一首鍵會控制有聲音的那個視窗。

**群組**（在「一般 › 視窗」建立）有自己的規則：群組裡同時只播放一個（其他的會暫停，並維持暫停）、只有一個有聲音，或兩者都要。在視窗的「顯示」頁選擇它的群組（選「新增群組…」可以直接建立一個），或在設定的側邊欄把視窗拖到別的群組。

### 一般

<img src="docs/settings-general.png" width="560" alt="「一般」頁：分成視窗、快捷鍵、連線和 App">

| 預設快捷鍵 | 動作 |
| --- | --- |
| ⌃⌥⌘H | 暫時隱藏全部視窗，或顯示回來 |
| ⌃⌥⌘C | 暫時隱藏攝影機視窗，例如分享螢幕之前 |
| ⌃⌥⌘P | 全部暫停或恢復 |

「快捷鍵」可以更改這些按鍵；「連線」有 UniFi Protect、Home Assistant 和 yt-dlp；「App」有語言、登入時啟動、「清除快取」和「解除安裝 Porthole…」。

## 從 Home Assistant 控制

1. 在 Home Assistant 安裝 **Mosquitto broker** 附加元件，設定 **MQTT** 整合，再新增一個給 Porthole 用的使用者。
2. 在 Porthole 的「一般 › 連線」打開「讓 Home Assistant 控制視窗」，填入 Home Assistant 的位址和那個使用者，按「儲存並連線」。

Home Assistant 會自動出現 Porthole 裝置，每個視窗都有顯示、播放、靜音、放大的開關、音量，以及重新連線的按鈕。放大的視窗在關掉開關或點一下視窗後復原。可以放進儀表板和自動化，例如門鈴響時放大大門的畫面。關掉這個設定就會移除裝置。

## 從其他 app 控制

從「捷徑」或腳本打開 `porthole://` 網址：

```sh
open "porthole://zoom/Front%20Door?size=8x4&seconds=15"
```

| 網址 | 動作 |
| --- | --- |
| `show/名稱`、`hide/名稱`、`toggle/名稱` | 顯示或隱藏 |
| `pause/名稱`、`resume/名稱` | 暫停或播放 |
| `mute/名稱`、`unmute/名稱` | 關掉或打開聲音 |
| `zoom/名稱?size=6x3&seconds=10`、`unzoom/名稱` | 暫時放大 |
| `reconnect/名稱` | 重新連線 |
| `cameras/hide`、`cameras/show` | 暫時隱藏或顯示攝影機視窗 |

名稱填 `all` 代表全部視窗。名稱要做網址編碼。這些指令不能改網址或設定。

## 隱私

- 攝影機影像用一般 RTSP 傳送，沒有加密，請在信任的網路上使用。
- 網址、Protect 的 API 金鑰和 MQTT 密碼存在 `~/Library/Application Support/Porthole/`，只有你的帳號能讀。有攝影機的網址就能看攝影機。
- 只會送視窗的名稱和狀態給 Home Assistant，不會送網址。這個連線沒有加密，能寫入 broker 的人都能控制視窗。
- 沒有任何追蹤。Porthole 只會連到你的攝影機、YouTube、你設定的 Home Assistant，以及 GitHub（下載和更新用來找 YouTube 串流的 [yt-dlp](https://github.com/yt-dlp/yt-dlp)）。

## 注意事項

- 實際的攝影機只測過 UniFi Protect。攝影機的聲音不會播放。
- 網頁和 YouTube 視窗裡面不能點，整個視窗都是拖曳用的。
- 分享螢幕時攝影機視窗還是看得到，請先按 ⌃⌥⌘C。
- YouTube 播不出來時，可能要更新 yt-dlp：選單 ›「更新 yt-dlp」。
- 要移除 Porthole 和它留下的所有檔案，請用「一般 › App」的「解除安裝 Porthole…」。直接拖到垃圾桶會留下檔案。
- 出問題時，選單的「除錯訊息」會顯示每個視窗在做什麼。Porthole 如果意外結束，下次選單會提供當機報告。

## 授權

MIT，請看 [LICENSE](LICENSE)。
