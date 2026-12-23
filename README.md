<div align="center">

<picture>
  <source media="(prefers-color-scheme: light)" srcset="assets/banner-light.png" />
  <img src="assets/banner-dark.png" alt="DisplayDeck - total control of your Mac's displays and windows" width="880" />
</picture>

Disable & enable screens, Force HiDPI, brightness with EDR boost, color warmth (with auto-night), window tiling/snapping, transparency, blur, keep-on-top & picture-in-picture, keep-awake, remote access.

[![Release](https://img.shields.io/github/v/release/pyxis3-ai/displaydeck?style=flat-square&color=2ea44f)](https://github.com/pyxis3-ai/displaydeck/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-3da639?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14%2B-000?style=flat-square&logo=apple&logoColor=white)](#requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple_Silicon-555?style=flat-square)](#requirements)
[![Objective-C](https://img.shields.io/badge/Objective--C-438eff?style=flat-square)](#how-it-works)
[![Website](https://img.shields.io/badge/displaydeck.pyxis3.ai-635bff?style=flat-square&logo=githubpages&logoColor=white)](https://displaydeck.pyxis3.ai/?utm_source=github&utm_medium=readme&utm_campaign=displaydeck)

<sub>

[**Features**](#features) | [**Screenshots**](#screenshots) | [**Install**](#install) | [**Requirements**](#requirements) | [**How it works**](#how-it-works) | [**FAQ**](#faq) | [**Support**](#support--sponsors) | [**License**](#license)

</sub>

</div>

---

> [!NOTE]
> **One mug in your menu bar instead of a stack of paid utilities** - free and open-source, under 1 MB, with no telemetry, no subscription, and no background daemon. Built entirely on Apple's own (private) frameworks; nothing third-party is bundled and nothing is phoned home.

## Features

|                                  |                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| -------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Disable / enable any display** | Turn off the built-in panel in clamshell/headless setups so it stays off when the lid opens. Optionally auto-disable the built-in whenever an external monitor connects - with a **failsafe** that re-enables the built-in if a disconnect (or a stale/phantom external entry) would otherwise leave you with no usable screen.                                                                                                                                                                                                                                                           |
| ◑ **Contrast**                   | A per-display slider that bends tones into an S-curve in the gamma table so text and edges stand out. No capture, no lag.                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| ◐ **Sharpen**                    | A per-display slider that applies an unsharp mask to the whole screen so small text reads crisper at "More Space" sizes. Composed in the window server from backdrop layers - no Screen Recording permission, no capture lag. An optional **shader mode** captures the screen and sharpens it on the GPU instead; that one needs Screen Recording permission.                                                                                                                                                                                                                             |
| ⤢ **Force HiDPI**                | Add crisp scaled (retina) resolutions to displays that don't natively offer them, via a mirrored private `SLVirtualDisplay`, plus a "More Space" supersampling tier. Optionally writes **persistent "extra HiDPI resolutions" override plists**.                                                                                                                                                                                                                                                                                                                                          |
| **Brightness + boost**           | Built-in panel via `DisplayServices`, externals via DDC/CI, an inline **auto-brightness** toggle, and an **EDR boost above 100%** up to the display's real, learned headroom (mild on a built-in, big on a true XDR/HDR panel) - colors preserved, auto-suspends in Mission Control.                                                                                                                                                                                                                                                                                                      |
| **Warmth + auto-night**          | Per-display color-temperature slider (f.lux / Night-Shift style) via gamma ramps - 6500 K neutral → ~3400 K warm, persisted, restores native ColorSync at 0%. An **automatic night schedule** (moon toggle) eases warmth on at dusk and off by morning, hands-free.                                                                                                                                                                                                                                                                                                                       |
| **Window snapping**              | Tile the focused window to **halves, quarters, thirds / two-thirds, maximize, center**, or **restore** - via **global `⌃⌥` keyboard shortcuts**, **dragging to a screen edge/corner** (with a live preview), or the **Window** menu. Uses the Accessibility API; works on a stock machine.                                                                                                                                                                                                                                                                                                |
| **Window arrangement**           | Tile **every** window on the screen at once: a **2×2 grid**, or one window **centered _over_ the grid** (the others peek out around its edges). Toggle layouts, **promote** the focused window to the center, or **rotate** which window is centered - on global `⌃⌥⇧` shortcuts or the **Window → Arrange Windows** menu. Same Accessibility permission as snapping.                                                                                                                                                                                                                     |
| **Window transparency**          | Set per-app or all-window opacity for **any** app, via a self-contained scripting addition injected into Dock (no external tools). Optional **frosted-glass blur**, per-app **Keep on top**, and **Picture-in-Picture** (shrink a window into a still-usable floating corner).                                                                                                                                                                                                                                                                                                            |
| **Keep awake**                   | An IOKit caffeine assertion so the Mac and its display don't sleep - indefinitely (toggle) or for a set duration (15 min → 5 h). Replaces KeepingYouAwake.                                                                                                                                                                                                                                                                                                                                                                                                                                |
| **Remote access**                | Reach this Mac - and your **other Macs** - from anywhere, with **nothing to install on your Macs**. An auto-reconnecting **reverse-SSH** tunnel through a relay host _you_ control forwards **SSH**, **Screen Sharing**, and **file transfer (SFTP)**; no Tailscale/Headscale or third-party agent. Doubles as a **client**: peers on the same relay are **auto-discovered with live online status**, so you can Screen Share, SSH, or transfer files to them from the menu. Optionally **keeps the Mac awake** while on so it stays reachable, and surfaces **why** a connection failed. |
| **Text smoothing**               | Toggle macOS's grayscale antialiasing **on/off** (with Light, Medium and Strong levels before macOS 27) - a single **system-wide** switch that affects **every display, including the built-in** (`AppleFontSmoothing` isn't per-display). The effect is most visible on **non-Retina, external, or scaled** monitors; on a Retina panel it's subtle by design. (macOS 27 treats the setting as binary, so there it is only a switch.) Applies after a re-login.                                                                                                                          |

The menu-bar icon is an interactive **coffee mug**: left-click toggles keep-awake (filled cup = awake), right-click opens the menu.

## Screenshots

The menu-bar mug - an empty cup when idle, filled while keeping your Mac awake (left-click to toggle, right-click for the menu):

<p align="center"><img src="docs/assets/screenshots/menubar.png" width="300" alt="Menu-bar mug icon - empty when idle, filled when keeping awake" /></p>

The menu - a **Keep Awake** row with an inline toggle, per-display **Brightness** (with the inline **Ⓐ** auto-brightness toggle) and **Warmth** sliders (with the auto-night toggle), a **Window** snapping section, a **Remote Access** row, and per-app **Transparency** rows with frosted-glass, keep-on-top, and picture-in-picture toggles:

<p align="center"><img src="docs/assets/screenshots/menu.png" width="300" alt="Main menu" /></p>

**Light, color & transparency** - per-display **Brightness** (with the EDR boost above 100%) and **Warmth** (with the auto-night toggle), and per-app **opacity**, **keep-on-top** and **picture-in-picture**:

<p align="center">
  <img src="docs/assets/screenshots/brightness-warmth.png" width="330" alt="Brightness and Warmth sliders with auto-brightness and auto-night toggles" />
  <img src="docs/assets/screenshots/transparency.png" width="330" alt="Per-app transparency, keep-on-top, and picture-in-picture controls" />
</p>

**Remote access** - set the relay inline as a single `user@host:port`, copy this Mac's relay key, keep the Mac awake while on, and Screen Share / SSH / transfer files to your auto-discovered Macs (● live, ○ offline), all from the menu. If a connection fails, it tells you why:

<p align="center"><img src="docs/assets/screenshots/remote.png" width="500" alt="Remote Access submenu - relay field, status, this Mac's ports, relay key, and the list of Macs" /></p>

**Window snapping** - tile the focused window to halves, quarters, thirds, maximize or center, each with a layout glyph and a global `⌃⌥` shortcut:

<p align="center"><img src="docs/assets/screenshots/windowsnap.png" width="430" alt="Window snap menu with layout glyphs" /></p>

**Window arrangement** - tile every window into a 2×2 grid, or float one centered over the grid (the rest peek out around it); cycle layouts, promote, or rotate the centered window with `⌃⌥⇧` shortcuts:

<p align="center"><img src="docs/assets/screenshots/arrange.png" width="430" alt="Arrange Windows submenu - Grid 2×2, Centered over Grid, Cycle Layout, Promote to Main, Center Next/Previous, Restore" /></p>

Submenus - Keep-Awake durations, the single **Resolution** picker (every size at the display's highest refresh rate, ★ = panel-native, with the **Force HiDPI** "More Space" sizes in the same list), and the app-wide **Settings** (everything else is a switch next to the thing it controls):

<p align="center">
  <img src="docs/assets/screenshots/keepawake.png" width="330" alt="Keep Awake durations" />
  <img src="docs/assets/screenshots/resolution.png" width="330" alt="Resolution picker" />
</p>
<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="330" alt="Settings" />
</p>

## Install

**Homebrew** (cask):

```sh
brew install --cask pyxis3-ai/tap/displaydeck
```

<details>
<summary><b>From source</b></summary>

```sh
git clone https://github.com/pyxis3-ai/displaydeck.git
cd displaydeck
make install      # builds, signs, copies to /Applications, (re)launches
```

Needs Xcode Command Line Tools (`xcode-select --install`). Other targets: `make` (build only), `make test`, `make -j8 analyze` (Clang static analyzer), `make zip` (release artifact), `make clean`, `make uninstall`.

</details>

It launches at login by default - toggle that under the menu-bar icon → **Settings → Launch at Login**. The app is **self-signed** (not notarized), so Gatekeeper may warn on first open. The Homebrew cask strips the quarantine flag for you, so it just opens. If you installed it manually, either run `xattr -dr com.apple.quarantine /Applications/DisplayDeck.app`, or open **System Settings → Privacy & Security → Open Anyway** (on macOS 15 and later, right-click → Open does not bypass it).

## Uninstall

```sh
brew uninstall --cask displaydeck      # if installed via Homebrew
```

From source:

```sh
make uninstall      # removes the app + (with admin) the scripting addition & sudoers entry
```

## Requirements

- **macOS 14+ on Apple Silicon.**
- **Window transparency / blur / keep-on-top / picture-in-picture** need **SIP disabled** and the `-arm64e_preview_abi` boot-arg - these allow injecting the payload into Dock. First use prompts once for an admin password to install the scripting addition; afterwards it loads silently. _(Display / HiDPI / brightness / warmth work without them.)_
- **Window snapping** and **picture-in-picture** ask for Accessibility permission once. Snapping needs no SIP changes.
- **Remote access** needs a **relay host you can SSH into** (e.g. a cheap VPS or your homelab box) with a `tunnel` user that can only forward ports - see [Setting up a relay](#setting-up-a-relay). It uses macOS's built-in `/usr/bin/ssh` plus the system **Remote Login** and **Screen Sharing** toggles (turned on for you when you switch Remote Access on).
- **Sharpen's shader mode** needs Screen Recording permission. The default mode does not.

## Setting up a relay

Any Linux host you can reach over SSH from all your Macs works. Do this once on the relay (commands for Debian and Ubuntu):

```sh
sudo apt-get install -y curl
sudo useradd --create-home --shell /bin/sh tunnel
sudo install -d -m 700 -o tunnel -g tunnel /home/tunnel/.ssh
sudo install -m 600 -o tunnel -g tunnel /dev/null /home/tunnel/.ssh/authorized_keys
sudo curl -fsSL -o /usr/local/bin/dd-list-peers https://raw.githubusercontent.com/pyxis3-ai/displaydeck/main/tools/dd-list-peers
sudo chmod 755 /usr/local/bin/dd-list-peers
```

Then on each Mac:

1. Open **Remote Access** in the menu, type the relay as `tunnel@host:22`, and press Return.
2. Choose **Copy This Mac's Relay Key** and add the two copied lines to `/home/tunnel/.ssh/authorized_keys` on the relay. The first key can only forward ports, and only listen on this Mac's two; the second can only run `dd-list-peers`, which lists your Macs for the menu.
3. Turn on the **Remote Access** switch.

## How it works

- Disabling uses the private `CGSConfigureDisplayEnabled`; Force HiDPI mirrors the panel onto a private `SLVirtualDisplay` pinned to the desired logical size, and "extra HiDPI resolutions" writes display-override plists under `/Library/Displays/.../Overrides`.
- Transparency injects a payload into Dock (`task_for_pid` + an arm64e bootstrap) that calls `SLSSetWindowAlpha` / `SLSSetWindowBackgroundBlurRadius` / `SLSSetWindowLevel` over a private unix socket. The injection technique is adapted from [yabai](https://github.com/koekeishiya/yabai) (MIT); see `sa/loader.m`.
- Warmth loads per-channel gamma ramps with the public `CGSetDisplayTransferByTable`; the brightness boost is a borderless EDR overlay (`CAMetalLayer`, multiply blend). Its slider stops at the highest `maximumExtendedDynamicRangeColorComponentValue` seen on that display.
- Picture-in-Picture resizes/moves the real window through the Accessibility API (`AXUIElement`) and reuses Keep-on-top for the float.
- Window snapping moves/resizes the focused window through the same `AXUIElement` API; global shortcuts are registered as Carbon `RegisterEventHotKey` hot keys, and drag-to-snap watches a global mouse monitor to detect edge/corner drops.
- Remote access spawns `/usr/bin/ssh -N -R …` to publish this Mac's SSH/Screen-Sharing ports on relay loopback ports (chosen from the Mac's name the first time, then kept), auto-reconnecting via `NSTask`. Peer discovery is a read-only forced command on the relay that lists every authorized Mac's name and ports; connecting opens a `-L` forward to `vnc://localhost` or an SSH session that reaches the other Mac through the relay with a `ProxyCommand`.

Because these are private APIs, behaviour can change between macOS releases.

## Project layout

```
src/
  main.m              app entry point
  app/                AppDelegate - status item, menu, actions; MenuRows - sliders,
                      switches and buttons in menu rows; MenuGlyphs - icons
  display/            DisplayManager - on/off, resolutions, forced HiDPI;
                      HiDPIInjector - override plists; Brightness; BrightnessBooster;
                      ColorTemperature - warmth, contrast; Sharpen, SharpenShader;
                      Dithering; TextSmoothing; DisplayStore - per-display settings
  transparency/       WindowTransparency - in-app client for the Dock payload
  window/             WindowManager - tiling/snapping; WindowPiP - picture-in-picture;
                      AXWindow - Accessibility helpers
  power/              Caffeine - keep-awake power assertion
  remote/             RemoteAccess - tunnel, peers; RemoteParsing - relay address,
                      peer list and ssh errors
  common/             DDUtil - shared helpers; DDSession - log out, restart
sa/                   scripting addition injected into Dock (loader.m, payload.m) and
                      the message format it shares with the app (protocol.h)
tests/                unit and fuzz tests (make test)
tools/                build_icon.m - generates AppIcon.icns; regen-screenshots.sh and
                      ddshot.m - menu screenshots; dd-list-peers - runs on the relay
resources/            Info.plist
docs/                 the website, with the icon and screenshots this README shows
```

## FAQ

**Will this harm my Mac?**
No. It uses Apple's own frameworks (no kernel extensions), and everything it does is reversible - displays re-enable, warmth and brightness reset, windows restore, and quitting the app undoes the live overlays.

**Is the brightness boost real, or just a dimming trick?**
Real. It's an EDR (extended dynamic range) overlay that drives the panel past its normal 100%, as far as the display's _actual_ headroom goes - modest on a standard panel, large on an XDR/HDR one. Colors are preserved, and it auto-suspends during Mission Control.

**Why does window transparency need SIP disabled?**
Making another app's window transparent means injecting a small payload into Dock, which macOS only permits with SIP off plus the `-arm64e_preview_abi` boot-arg. Everything else - display control, HiDPI, brightness, warmth, keep-awake - works on a stock machine.

**Does it run on Intel Macs?**
No - Apple Silicon only. The boost relies on EDR and the Dock-injection path is arm64e.

**Will updating reset my settings?**
No. Brightness, warmth, and per-app preferences live in your user defaults and persist across updates.

## Contributing

Issues, ideas, and PRs are welcome - see **[CONTRIBUTING.md](CONTRIBUTING.md)** for build, test, and PR guidelines. Since everything rides on private macOS APIs, real-device verification is especially valued.

## Support & sponsors

DisplayDeck is free, open-source, and has no tracking or ads. If it's useful to you, you can support continued development - pay what you like, once or monthly:

<p align="center">
  <a href="https://donate.stripe.com/3cI6oI7Gh1PG0eV8MJ5kk00"><img src="https://img.shields.io/badge/%20Donate%20once-pay%20what%20you%20like-635bff?logo=stripe&logoColor=white" alt="Donate once via Stripe" height="30" /></a>
  &nbsp;
  <a href="https://buy.stripe.com/00wbJ2f8J51S9Pv1kh5kk01"><img src="https://img.shields.io/badge/%20Sponsor%20monthly-recurring-56c4e6?logo=stripe&logoColor=white" alt="Sponsor monthly via Stripe" height="30" /></a>
</p>

## License

[MIT](LICENSE) © 2026 PYXIS3
