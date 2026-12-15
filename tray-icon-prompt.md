# Porthole 選單列圖示生圖 prompt

選單列（system tray）圖示和 app 圖示的要求很不一樣：

- 實際顯示只有 18 × 18 pt，細節一多就糊掉。
- macOS 只使用圖的「形狀」，顏色由系統決定（淺色選單列畫成黑色，深色選單列畫成白色）。所以**只能有黑白兩色，不能有灰階、漸層、陰影**。
- 線條要粗。在 1024 px 的畫布上，線寬至少 90 px，縮小後才看得見。

## 設計概念

沿用 app 圖示的鏡頭：一個粗圓環，中間一個實心圓點，就是從正面看的鏡頭。右下角的小圓點呼應 app 圖示上的紅色指示燈。

## 輸出規格

- 1024 × 1024 px，正方形，PNG
- 純黑圖案，純白背景
- 圖案置中，佔畫布約 80%
- 不要任何文字

## 主要 prompt

```
A minimalist black glyph icon on a pure white background, 1024x1024, centered, filling about 80% of the canvas.

The glyph is a camera lens seen straight on, built from only three solid black shapes: one thick circular ring, one solid filled circle at the exact center with a clear white gap between it and the ring, and one small solid dot at the lower right, sitting in the white gap between the center circle and the ring.

The ring's stroke is very thick, about one tenth of the icon's width. All shapes are pure black (#000000) with crisp, hard edges. The background is pure white (#FFFFFF).

Style: flat vector pictogram, like an Apple SF Symbol or a macOS menu bar icon. Absolutely no gradients, no grey, no shading, no shadows, no highlights, no 3D, no texture, no outline around the canvas, no text, no letters, no watermark. Must stay recognizable when scaled down to 18 pixels.
```

## 變化版

### A. 更簡單：只有圓環和圓點

縮到 18 px 時最清楚。

```
A minimalist black glyph icon on a pure white background, 1024x1024, centered, filling about 80% of the canvas.

Only two solid black shapes: one very thick circular ring, and one solid filled circle at its exact center, with a wide white gap between them. Like a simple target or a camera lens seen straight on.

Pure black (#000000) on pure white (#FFFFFF), crisp hard edges, flat vector pictogram in the style of an Apple SF Symbol. No gradients, no grey, no shading, no shadows, no 3D, no text, no watermark.
```

### B. 舷窗：圓環上有四顆螺栓

呼應 Porthole 這個名字，但細節較多，小尺寸可能不清楚。

```
A minimalist black glyph icon on a pure white background, 1024x1024, centered, filling about 80% of the canvas.

A ship porthole seen straight on: one thick circular ring with four small round holes cut out of it at the top, bottom, left and right, like bolts. Inside the ring, a solid filled black circle at the center with a clear white gap around it.

Pure black (#000000) on pure white (#FFFFFF), crisp hard edges, flat vector pictogram in the style of an Apple SF Symbol. No gradients, no grey, no shading, no shadows, no 3D, no text, no watermark.
```

## 如果結果不理想

- **出現灰階或陰影**：結尾再加 `two colors only: pure black and pure white, nothing else`。
- **線條太細**：加上 `make every stroke twice as thick`。
- **細節太多**：改用變化版 A。
- **畫成彩色或立體的鏡頭**：加上 `this is a flat one-color symbol, not an illustration`。

## 拿到圖之後

把圖放進專案目錄，執行：

```sh
swift Scripts/make-tray-icon.swift <圖檔>
Scripts/build-app.sh --run
```

第一個指令會把黑色部分轉成不透明、白色轉成透明，裁掉留白，輸出 `Resources/TrayIcon.png`（18 px）和 `Resources/TrayIcon@2x.png`（36 px）。沒有這兩個檔案時，app 用系統內建的攝影機符號。
