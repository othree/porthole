# Porthole

Small, widget-like video windows for the macOS desktop. Each window plays one thing: an RTSP camera (built for UniFi Protect), a YouTube live stream or video, a rotation of several streams, a picture, or any web page. Windows look like desktop widgets, snap to the widget grid, and can stay on top.

[繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · For developers: [DEVELOPMENT.md](DEVELOPMENT.md)

<img src="docs/window.png" width="344" alt="A Porthole window playing a test stream, with the stream details shown in the corner">

> **Status:** a personal project in daily use by its author. The interface is in English, Japanese and Traditional Chinese, following the language macOS uses (an app's language can also be set in *System Settings › General › Language & Region › Applications*). The RTSP player has been tried with UniFi Protect cameras, including switching between resolutions, but not with other makes. See [Limitations](#limitations).

## Features

- **RTSP cameras**, played by a small built-in client (H.264 and H.265, RTP over TCP). Paste a UniFi Protect `rtsps://` address and it is rewritten to the plain `rtsp://` one.
- **YouTube** live streams and videos, played by the system player when [yt-dlp](https://github.com/yt-dlp/yt-dlp) can find the stream, with YouTube's embedded player as the fallback.
- **Channels and lists**: give a window a YouTube channel and it plays whatever the channel has on air; give it a list (typed in, or a `.txt`/`.md` file) and it rotates through it. A picker window with cover images switches between streams.
- **Widget look**: rounded, borderless windows in the four widget sizes, snapping to the same grid macOS lays desktop widgets on.
- **Quiet by default**: windows start muted and pause themselves when they cannot be seen; while the screen is off, locked or showing the screen saver, every window without sound pauses. Only one window is heard at a time: the one you played or unmuted last. Others with sound on give it up for now and get it back when that one stops; a window you muted stays muted (a setting turns this off). Windows kept on top step behind a video or app played full screen on the same screen, and come back when it ends. YouTube is played at a resolution no larger than the window needs, and a camera with several streams is played from the smallest one that is enough.
- **Click, double-click and hold do what you choose**, per window: play/pause, sound on/off, next stream, reconnect, fill or fit, the stream picker, or opening an app or address. A hold can also enlarge the window (4×2, 6×3, 8×4) or play its sound while the button is down. By default a hold enlarges, a double-click opens and a click does nothing.
- **Quick to start**: each window's last picture is kept on quitting and shown while the next launch connects; a YouTube stream address, once looked up, is reused until it expires.
- **UniFi Protect**: with an API key, pick cameras from the console, and have a window enlarge or flash when its camera sees a doorbell ring, a person or a vehicle.
- **Menu bar app**: no Dock icon. The menu shows each window's state, total traffic split into local network and internet, and the app's CPU, GPU and memory use.

## Install

Porthole needs macOS 15 or later, on Apple silicon or Intel.

**Download**: get `Porthole-<version>.zip` from the [latest release](https://github.com/othree/porthole/releases/latest), unzip it and move `Porthole.app` to `/Applications`. The app is not notarized by Apple, so the first time macOS refuses to open it. Open *System Settings › Privacy & Security*, scroll down to the message about Porthole and click **Open Anyway**. It opens normally after that.

**Or build it** with Xcode (Swift 6 or later) installed:

```sh
git clone https://github.com/othree/porthole.git
cd porthole
Scripts/build-app.sh --install    # builds Porthole.app, puts it in /Applications and opens it
```

Run `Scripts/build-app.sh --run` later to update it. More in [DEVELOPMENT.md](DEVELOPMENT.md).

The app is signed ad hoc. On first launch it offers to move itself to `/Applications`. Only one copy runs at a time: opening it again brings up the settings of the copy already running.

macOS asks for permission to reach devices on the local network the first time a camera window connects. Allow it.

## Setting up a window

Open **Settings…** from the menu bar icon, or right-click a window and choose **Settings for This Window…**.

<img src="docs/settings.png" width="680" alt="The settings window: a list of windows on the left, and the name and address of the selected one">

To add a window without typing, drag links or files onto the **menu bar icon**: the window is saved and shown at once. Dragging them onto the list of windows in Settings adds one there instead, to look over before **Save and Connect**, and dragging them onto the address field adds them as lines of its list. Links can be web pages, YouTube or cameras; files can be pictures, a folder of pictures (a slideshow) or a `.txt` or `.md` list. Several at once become one window with a list. Pictures from the Photos app need to be exported first, since Photos only hands over a copy later.

The sidebar lists **General** and each window. A window has three pages:

| Page | What is on it | Takes effect |
| --- | --- | --- |
| Source | name and address | on **Save and Connect** |
| Display | shown or hidden, size, fill mode, window level, all desktops, stream details, volume | at once |
| Mouse | what a click, a double-click and a hold do; what "open" opens | the three actions at once; what to open on Save and Connect |

### What the address can be

| Address | Result |
| --- | --- |
| `rtsp://…` or Protect's `rtsps://…:7441/…?enableSrtp` | A camera. The Protect form is rewritten to `rtsp://…:7447/…`. |
| Several camera addresses on one line, separated by spaces | The same camera in several resolutions. The app measures each one and plays the smallest one that covers the window, including while it is held enlarged, changing over without a gap. For a sharper picture, set *Camera quality* on the Display page to *One higher* or *Highest*. |
| A YouTube video or live URL (`watch?v=`, `youtu.be/`, `/live/`, `@handle/live`) | That video. A video that is not live repeats forever. |
| A YouTube channel (`youtube.com/@handle`, `/channel/UC…`) | Every live stream the channel has on air; one plays, the picker offers the rest. Needs yt-dlp. |
| Several lines, one address each | A list. Any of the above can be mixed, channels included. Text after an address is its name. |
| A path to a `.txt` or `.md` file | The same list, read from the file. Markdown bullets and `[name](url)` links are understood; headings are skipped. |
| An address ending in a picture's file type (`.jpg`, `.png`, `.gif`, `.heic`, `.webp`…) | The picture. Animated GIFs play. Once downloaded it is kept on this Mac and not downloaded again, unless the window's Display page asks for an update every minute to every hour; reconnecting always downloads it again. |
| A path to a picture on this Mac (`/…`, `~/…` or `file://…`) | The picture, read again whenever the file changes. |
| A path to a folder on this Mac | A slideshow of the pictures in it (not its subfolders), in the order Finder sorts their names. Pictures added or removed are noticed as it goes. |
| Any other `https://` address | The page, shown as it is; or the picture, when the server says it sends one (a camera's snapshot address, say). |

In a channel or list window, the next stream starts when the current one ends, wrapping round to the first. Broadcasts that are over are skipped. Channel listings are refreshed every 10 minutes and kept between launches.

A list or folder with several pictures is a slideshow: each picture stays for the window's *Slide duration* (5 seconds to 1 hour, 10 seconds by default) and fades into the next, in order or, with *Shuffle*, in no set order. Both are on the Display page. Pausing stays on the current picture; the slideshow also waits while the window cannot be seen.

## Using it

- **Move**: drag the window. It snaps to the widget grid; hold ⌘ to place it freely.
- **Pause**: the round button at the top left, shown while the pointer is over the window. Playing again jumps to the newest point of a live stream. A paused window stays paused across restarts and shows the picture it was paused on.
- **Volume** (YouTube): the speaker at the top right mutes; resting on it opens a slider. Scrolling over the window changes the volume too.
- **Click, double-click, hold**: as set on the Mouse page. By default a double-click opens: the stream picker in a channel or list window, the video's page in a YouTube window, or whatever the window is set to open. When both a click and a double-click have actions, a click waits for the system's double-click interval before it runs.
- **Right-click**: everything else for that window.
- **Menu bar**: the same per-window menus, plus pause all and resume all, putting windows away for now, settings and the debug log.

### Keyboard shortcuts

They work in any app. These are the defaults; on the General page of the settings each can be changed to other keys or cleared, or all turned off:

| Default keys | Action |
| --- | --- |
| ⌃⌥⌘H | Put all windows away for now, or bring them back |
| ⌃⌥⌘C | Put camera windows away for now, or bring them back (before sharing your screen, say) |
| ⌃⌥⌘P | Pause all, or resume |

A shortcut needs ⌘, ⌥ or ⌃, except F1–F20, which may stand alone. Keys another app already holds are marked with a warning. Windows put away stop playing, but this is not saved: they come back when the app is restarted.

### Media keys

The keyboard's play/pause, next and previous keys work on the window that plays with its sound on: play/pause pauses it or plays it again, and next and previous switch streams in a list or channel. The window shows in Control Center's Now Playing meanwhile. While every window is muted, Porthole leaves the keys to other apps. It tells the system it is playing only when a window starts playing with sound, is paused or played, or gets a key press, so a stream moving on by itself does not take the keys back from another app.

### Schedules

Each window can be set to show or play only on some days and between two times (the Display page of the settings). Outside the times it either:

- **Hide and Stop**: the window is put away until the times come round.
- **Pause**: the window stays on screen. What was playing pauses when the times end and plays again when they start; a window you paused yourself stays paused. Pressing play outside the times plays it until the times next end.

An end before the start runs past midnight: 22:00–07:00 is that night until the next morning.

### Commands by address

Other apps and scripts can control windows with `porthole://` addresses, such as `open "porthole://zoom/Front%20Door"` in a terminal, or an Open URL action in Shortcuts:

| Address | Action |
| --- | --- |
| `porthole://show/name`, `hide/name`, `toggle/name` | Show, hide or toggle, as in the menu |
| `porthole://pause/name`, `resume/name` | Pause, resume |
| `porthole://zoom/name?size=8x4&seconds=15` | Show it larger for a while. Sizes are `4x2`, `6x3` and `8x4`; by default the window's enlarge size, for 10 seconds |
| `porthole://unzoom/name`, `reconnect/name` | Back to size early, reconnect |
| `porthole://mute/name`, `unmute/name` | Mute, turn the sound on (`all` for every window) |
| `porthole://cameras/hide`, `cameras/show`, `cameras/toggle` | Put camera windows away for now, or bring them back |

The name is the window's name, percent-encoded; `all`, or no name, means every window. Home Assistant can run `open` on the Mac over SSH, to enlarge the front door camera when the doorbell rings, for example.

The commands can only show, hide, pause and enlarge; they cannot change addresses or settings. A web page can trigger them with a link too, but the browser asks first whether to open Porthole.

Windows that cannot be seen (on another desktop, or fully covered) pause after 3 seconds and resume when they come back, unless their sound is on. Windows appear on all desktops by default, which keeps them visible; turn that off per window to have them pause when you switch desktops.

### UniFi Protect

With an API key from your UniFi console, Porthole can talk to Protect directly:

- **Pick a camera.** On a window's Source page, *Add from Protect…* lists the cameras and fills in the camera's high, medium and low stream addresses, turning on any that are off.
- **React to events.** On the Display page, a window can enlarge (to its enlarge size) or flash a colored frame (red by default) when its camera reports a doorbell ring, a person, a vehicle, an animal, a package or motion. The window is matched to its camera by its stream address, so windows set up by hand work too.

To set it up, create an API key on the console under *Settings › Control Plane › Integrations* (an administrator account is needed; the key is shown only once), then enter the console's address and the key on the General page. Events arrive over the console's WebSocket subscription and reconnect on their own when the network comes back or changes (another Wi-Fi, a phone hotspot, a VPN); camera windows do the same.

### Open actions

When a click, double-click or hold is set to "open", it opens something of your choice: an app, an address or file in a chosen app, or an app with launch arguments. For Chrome, Edge, Brave, Vivaldi and Chromium a profile can be chosen. macOS does not let one app read another's data, so the profile list is read from the browser's `Local State` file once, after you pick that file in an open panel; the profile's folder name can also be typed in.

## YouTube and yt-dlp

Porthole tries, in order:

1. **The system player.** yt-dlp looks up the stream's address and AVPlayer plays it. Light on resources and free of the embedded player's overlays.
2. **YouTube's embedded player**, when there is no yt-dlp, or the lookup or playback keeps failing.
3. **The YouTube page itself**, for addresses that cannot be embedded.

When a YouTube window finds no yt-dlp, the app downloads the official standalone build from yt-dlp's GitHub releases into `~/Library/Application Support/Porthole/bin/`, and installs it only if it matches the SHA-256 published with the release. A copy already on the system (Homebrew, `~/.local/bin`) is used if the app has none of its own. It is checked for updates once a day.

Looking streams up with yt-dlp is not a method YouTube supports. It can stop working when YouTube changes something; the app then falls back to the embedded player until yt-dlp is updated.

## Privacy and security

- **Camera streams are not encrypted.** The app uses plain RTSP, so video crosses the network in the clear. Use it on a network you trust.
- **Stream addresses** are kept in `~/Library/Application Support/Porthole/streams.json`, readable only by your user account. A camera address is all it takes to watch the camera, so treat that file accordingly. The Protect API key is kept the same way, in `protect.json` beside it; it opens every camera on the console. Porthole accepts the console's self-signed certificate, for the console's address only, and remembers it: if the console later shows a different one, Porthole stops connecting, without sending the key, until you click Save and Connect again. The key is only ever sent over HTTPS. Everything else is in the app's ordinary preferences. The log files (`logs/`) mention window names, video titles and camera hosts, but not full addresses, and stay on this Mac.
- **Downloaded pictures** are kept in `~/Library/Application Support/Porthole/images/`, readable only by your user account. Copies not downloaded again for 90 days are removed.
- **Network connections** the app makes on its own: to your cameras; to YouTube and its video servers; to `github.com` for yt-dlp and its updates; and to YouTube's oEmbed endpoint and image server for titles and cover images. There is no telemetry.

## Limitations

- Of real cameras, only UniFi Protect ones have been tried.
- Camera audio is not played.
- YouTube and web windows do not take clicks (the whole window is a drag handle), so you cannot sign in or operate a page inside one.
- Releases are not notarized by Apple; see [Install](#install) for opening one the first time.
- Camera windows are not hidden by themselves while you share your screen. Since macOS 15, ScreenCaptureKit, which screen sharing uses, ignores a window's request not to be shared, and there is no public way to tell that the screen is being shared; press ⌃⌥⌘C before sharing.

## Clearing caches and uninstalling

The *Storage* section of the General settings page shows what the caches take: downloaded web pictures, each window's last picture and web caches. *Clear Caches* removes them; they are downloaded again as needed, and settings, addresses and yt-dlp stay.

*Uninstall Porthole…* removes everything Porthole keeps on this Mac: its folder in `~/Library/Application Support` (settings, stream addresses, the Protect key, pictures, the log and yt-dlp), its caches and web data in `~/Library`, its preferences and keychain items, and opening at login. It then moves the app to the Trash and quits. It asks first, and cannot be undone. Dragging the app to the Trash instead leaves those files behind.

## When something goes wrong

- **Debug Log** in the menu shows each window's connection steps, codec, resolution, frame rate and bitrate. Its **Log Files** button shows the same log, kept in `~/Library/Application Support/Porthole/logs/`, in Finder.
- When the app did not quit normally last time, the menu shows **⚠︎ Did Not Quit Normally Last Time…**, which leads to macOS's crash report, if there is one, and the log from before the end. Those are the most useful things to attach to a bug report.

## License

MIT. See [LICENSE](LICENSE).
