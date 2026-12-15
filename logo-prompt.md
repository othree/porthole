# Porthole app 圖示生圖 prompt

把下面的 prompt 貼給可以生圖的 AI 工具。prompt 用英文寫，多數生圖工具對英文的理解最穩定。

## 設計概念

- **船艙舷窗（porthole）**：一個圓形厚框的窗，呼應 app 名稱，也代表「透過一個小窗看另一個地方」。
- **鏡頭**：舷窗的玻璃同時是攝影機鏡頭，有同心圓的鏡片反光。
- **即時**：一個小紅點，代表 live。

## 輸出規格

- 1024 × 1024 px，正方形，PNG
- 圖案滿版，**不要**自己畫圓角、外框或陰影（macOS 會自動套圓角遮罩）
- 主體置中，四周留約 10% 的安全邊距
- 不要任何文字

## 主要 prompt

```
A macOS app icon, 1024x1024, full-bleed square canvas with no rounded corners, no border and no drop shadow.

Subject: a single ship porthole window viewed straight on, centered, filling about 70% of the canvas. The porthole has a thick brushed-metal circular frame in warm silver with four small evenly spaced bolts. Inside the frame, the glass doubles as a camera lens: deep navy-to-teal concentric glass rings with a soft curved highlight across the upper left, and a dark pupil at the center. A small glowing red dot sits at the lower right of the glass, suggesting a live feed.

Background: a smooth vertical gradient from deep ocean blue at the top to dark navy at the bottom, completely plain.

Style: modern Apple macOS app icon, clean semi-flat 3D with soft studio lighting, subtle glass translucency and gentle depth, crisp edges, minimal detail, readable at 32 pixels. No text, no letters, no watermark, no extra objects.
```

## 變化版

### A. 極簡平面版

小尺寸（選單列、Finder 清單）辨識度最好。

```
A minimalist macOS app icon, 1024x1024, full-bleed square canvas with no rounded corners, no border and no drop shadow.

A flat geometric porthole centered on the canvas: one thick white ring, a smaller concentric teal ring inside it, and a solid dark navy circle at the center. A single small red dot at the lower right inside the ring. Background is a solid deep blue with a very subtle top-to-bottom gradient.

Style: flat vector, bold simple shapes, three or four colors only, generous padding, no texture, no text, no watermark.
```

### B. 玻璃質感版

配合近年 macOS 的半透明玻璃風格。

```
A macOS app icon in a translucent layered-glass style, 1024x1024, full-bleed square canvas with no rounded corners, no border and no drop shadow.

A circular porthole made of stacked frosted-glass layers, centered: an outer ring of thick clear glass with bright rim highlights, a middle ring of tinted teal glass, and an inner dark lens with a soft specular highlight. A tiny luminous red dot floats at the lower right. Light refracts softly through the layers.

Background: smooth gradient from cyan-blue at the top to deep indigo at the bottom.

Style: Apple-like glass material, soft diffuse lighting, high clarity, minimal, no text, no watermark, no extra objects.
```

### C. 只要圖案（給 Icon Composer 分層用）

Xcode 的 Icon Composer 可以把前景與背景分層，讓系統套用玻璃效果與深色、單色外觀。這個版本只生前景圖案。

```
A single porthole emblem on a pure white background, 1024x1024, centered, filling about 65% of the canvas.

A thick circular ring with four small bolts, a concentric inner ring, and a solid circle at the center, with one small dot at the lower right inside the ring. Solid flat shapes in dark navy only, no gradients, no shadows, no texture, no text.

Style: clean vector pictogram, uniform stroke weight, high contrast, suitable for use as a foreground layer.
```

生好後去背，把圖案當前景層匯入 Icon Composer，背景漸層在 Icon Composer 裡設定。

## 如果結果不理想

- **出現文字或字母**：在 prompt 結尾再加一次 `absolutely no text or letters`。
- **自己畫了圓角或陰影**：加上 `the artwork must extend to all four edges of the square canvas`。
- **細節太多、縮小後糊掉**：改用變化版 A，或加上 `simplify, fewer details, bolder shapes`。
- **紅點太搶眼**：加上 `the red dot is small, about 5% of the icon width`。

## 拿到圖之後

1. 縮到 32 × 32 px 看一次，確認還認得出是舷窗。
2. 放在淺色與深色桌布上各看一次。
3. 選定後放進專案，里程碑 5 會把它做成 app 圖示。
