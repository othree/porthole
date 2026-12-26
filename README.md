# Porthole

Little video windows for your Mac desktop, shaped like widgets. Each one shows a camera, a YouTube stream, a slideshow or a web page.

[繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · For developers: [DEVELOPMENT.md](DEVELOPMENT.md)

<img src="docs/windows.png" width="700" alt="Four Porthole windows on a desktop: two cameras, one showing its stream details; a YouTube video with its pause button and volume slider; and a slideshow">

<sub>Video: *Big Buck Bunny*, © Blender Foundation, CC BY 3.0.</sub>

## What it does

- **Cameras**: UniFi Protect and other RTSP cameras (H.264, H.265).
- **YouTube**: videos, live streams, or everything a channel has on air.
- **Pictures and pages**: a picture, a folder as a slideshow, or a web page.
- **Lists**: several of the above in one window, played in turn.
- **Widget look**: the four widget sizes, snapping to the desktop's widget grid.
- **Stays out of the way**: starts muted, pauses when hidden, and only one window is heard at a time.
- **Menu bar app**: no Dock icon.

The interface is in English, Japanese and Traditional Chinese. It follows your Mac's language, or pick one under General › App.

## Install

Needs macOS 15 or later.

1. Download `Porthole-<version>.zip` from the [latest release](https://github.com/othree/porthole/releases/latest) and unzip it.
2. Move `Porthole.app` to Applications and open it.
3. The first time, macOS blocks it, as it is not notarized. Open **System Settings › Privacy & Security** and click **Open Anyway**.
4. When a camera window first connects, allow access to the local network.

To build it yourself instead, see [DEVELOPMENT.md](DEVELOPMENT.md).

## Add a window

**Quickest:** drag a link, a picture or a folder onto the Porthole icon in the menu bar.

**Or:** open **Settings…** from the menu bar icon, click **+**, enter an address and click **Save and Connect**.

<img src="docs/settings-source.png" width="560" alt="The Source page of the settings: the window's name and address">

| Enter | You get |
| --- | --- |
| `rtsps://…:7441/…` from UniFi Protect | A camera. Put a camera's high, medium and low addresses on one line, and the one that suits the window's size plays. |
| A YouTube video or live address | That video |
| A YouTube channel (`youtube.com/@name`) | Its live streams; double-click the window to pick one |
| A picture's address or path | The picture |
| A folder | A slideshow |
| Several lines | A list, played in turn |
| Any other `https://` address | The web page |

With a UniFi Protect API key (under General › Connections), **Add from Protect…** fills in a camera's addresses for you.

## Use it

- **Drag** a window to move it. It snaps to the grid; hold ⌥ to place it freely. With ⌘ or ⌥ down a press only ever moves the window, whatever clicks and holds are set to do.
- **Hover** to show the pause button and the volume.
- **Right-click** for everything else about that window.
- **The menu bar icon** lists every window, with pause all and settings.

<img src="docs/menu.png" width="440" alt="The menu bar menu: network and resource use, the windows, pause all, putting windows away, and settings">

### Display

<img src="docs/settings-display.png" width="560" alt="The Display page: size, fill mode, window level, desktops, stream details and camera quality">

Size, fill or fit, on top or on the desktop, which desktops, and camera quality. Further down: **Schedule**, to show or play only at set times, and **Protect events**, to enlarge or flash the window when its camera sees a person, a vehicle or a doorbell ring.

### Mouse

<img src="docs/settings-mouse.png" width="560" alt="The Mouse page: what a click, a double-click and a hold do">

Choose what a click, a double-click and a hold do: pause, sound on or off, next stream, reconnect, enlarge while held, listen while held, or open an app or address.

### Sound

Only one window is heard at a time: the one you played or unmuted last. The others go quiet, and get their sound back when it stops. Windows you muted yourself stay muted. Your keyboard's play/pause and next keys control the window you hear.

**Groups** (General › Windows) keep their own rules: in a group, only one window plays (the others pause and stay paused), only one is heard, or both. Pick a window's group on its Display page, where **New Group…** makes one on the spot, or drag it between groups in the settings sidebar.

### General

<img src="docs/settings-general.png" width="560" alt="The General page: tabs for windows, shortcuts, connections and the app">

| Default shortcut | Action |
| --- | --- |
| ⌃⌥⌘H | Put all windows away, or bring them back |
| ⌃⌥⌘C | Put camera windows away, say before sharing your screen |
| ⌃⌥⌘P | Pause all, or resume |

**Shortcuts** changes these keys. **Connections** has UniFi Protect, Home Assistant and yt-dlp; **App** has the language, opening at login, **Clear Caches** and **Uninstall Porthole…**.

## Control it from Home Assistant

1. In Home Assistant, install the **Mosquitto broker** add-on, set up the **MQTT** integration, and add a user for Porthole.
2. In Porthole, under General › Connections, turn on **Let Home Assistant control the windows**, enter Home Assistant's address and that user, and click **Save and Connect**.

A Porthole device appears by itself, with switches for each window's visibility, playback, mute and enlarging, its volume, and a button to reconnect. An enlarged window goes back when you turn the switch off or click the window. Use them on dashboards and in automations, say to enlarge the front door when the bell rings. Turning the setting off removes the device.

## Control it from other apps

Open a `porthole://` address from Shortcuts or a script:

```sh
open "porthole://zoom/Front%20Door?size=8x4&seconds=15"
```

| Address | Action |
| --- | --- |
| `show/NAME`, `hide/NAME`, `toggle/NAME` | Show or hide |
| `pause/NAME`, `resume/NAME` | Pause or play |
| `mute/NAME`, `unmute/NAME` | Sound off or on |
| `zoom/NAME?size=6x3&seconds=10`, `unzoom/NAME` | Enlarge for a while |
| `reconnect/NAME` | Reconnect |
| `cameras/hide`, `cameras/show` | Put camera windows away, or back |

Use `all` as the name for every window. These cannot change addresses or settings.

## Privacy

- Camera video uses plain RTSP, unencrypted, so use it on a network you trust.
- Addresses, the Protect API key and the MQTT password are kept in `~/Library/Application Support/Porthole/`, readable only by you. A camera address is all it takes to watch that camera.
- Home Assistant is sent the windows' names and states, never addresses. That connection is not encrypted, and whoever can write to the broker can control the windows.
- No telemetry. Porthole connects only to your cameras, YouTube, your Home Assistant if you set it up, and GitHub, to get and update [yt-dlp](https://github.com/yt-dlp/yt-dlp), which finds YouTube streams.

## Good to know

- Of real cameras, only UniFi Protect ones have been tried. Camera audio is not played.
- You cannot click inside web or YouTube pages: the whole window is for dragging.
- Screen sharing still shows camera windows. Press ⌃⌥⌘C first.
- If YouTube stops playing, yt-dlp may need an update: menu › **Update yt-dlp**.
- To remove Porthole and everything it keeps, use **Uninstall Porthole…** under General › App. Dragging it to the Trash leaves its files behind.
- When something goes wrong, the menu's **Debug Log** shows what each window is doing. If Porthole quit unexpectedly, the menu offers the crash report the next time.

## License

MIT. See [LICENSE](LICENSE).
