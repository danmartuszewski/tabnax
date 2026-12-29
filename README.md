<h1 align="center">
  <img src="website/assets/tabnax-icon.png" width="64" alt=""><br>
  Tabnax
</h1>

<p align="center">
  <strong>Jump to a window, browser tab, or app.</strong><br>
  Hold <kbd>⌘</kbd>, tap <kbd>Tab</kbd>, then type its letter.
</p>

<p align="center">
  <a href="#install"><strong>Homebrew</strong></a> ·
  <a href="https://github.com/danmartuszewski/tabnax/releases/latest/download/Tabnax.dmg"><strong>Download DMG</strong></a> ·
  <a href="#try-it-without-installing">Try the demo</a><br>
  <sub>macOS 15+ &nbsp;·&nbsp; Apple silicon &nbsp;·&nbsp; Free and open source</sub>
</p>

<p align="center">
  <img src="website/assets/shortcut-diagram.svg" width="820" alt="Illustrated example. Hold Command, tap Tab, then press J for a draft, K for research, or L for an outline.">
</p>

<p align="center">
  In this example, <kbd>K</kbd> takes you to your research and <kbd>J</kbd> brings you back to your draft.<br>
  <sub>Tabnax assigns letters automatically. Open another window and the letters stay put.</sub>
</p>

## Install

Install with **Homebrew** on an Apple silicon Mac running macOS 15 Sequoia or later.

```sh
brew install --cask danmartuszewski/tap/tabnax
open -a Tabnax
```

Or [download **Tabnax.dmg**](https://github.com/danmartuszewski/tabnax/releases/latest/download/Tabnax.dmg), open it, and drag Tabnax to **Applications**.

Tabnax signs releases with its own certificate. Apple hasn't notarized them. The Homebrew cask clears the download quarantine. With the DMG, you'll need to approve the app once.

<details>
<summary><strong>Opening Tabnax after a DMG install</strong></summary>

1. Open Tabnax from **Applications**. If macOS says it can't verify the app, click **Done**.
2. Go to **System Settings → Privacy & Security** and scroll to **Security**.
3. Click **Open Anyway** next to Tabnax and confirm with Touch ID or your password.

The [latest release](https://github.com/danmartuszewski/tabnax/releases/latest) includes a SHA-256 checksum. See [how to verify the download](docs/RELEASING.md#verifying-a-download).

</details>

### First launch

Tabnax lives in the menu bar and opens Settings the first time you run it.

1. Click **Allow access…** and enable Tabnax in **System Settings → Privacy & Security → Accessibility**. This lets Tabnax handle the shortcut and bring windows forward.
2. Open **Downloads** and **Documents** in separate Finder windows. With Documents in front, hold <kbd>⌘</kbd> and tap <kbd>Tab</kbd>. Keep holding <kbd>⌘</kbd> as you type the letters beside Downloads.
3. Once Downloads comes forward, release <kbd>⌘</kbd>. A quick <kbd>⌘</kbd> <kbd>Tab</kbd> takes you back to Documents.

You can now switch windows and apps. To include individual tabs, [connect your browser](#browser-connections).

> **Prefer Apple's app switcher?** Tabnax takes over Command–Tab by default. Choose **Use ⌃⌥ Space** in **Settings → General** to keep Command–Tab for macOS.

<details>
<summary><strong>Updates and uninstall</strong></summary>

Tabnax asks before checking for updates automatically through Sparkle. Homebrew users can also run `brew upgrade --cask tabnax`.

Quit Tabnax from the menu bar and move it to the Trash, or run `brew uninstall --cask tabnax`. Add `--zap` to remove settings too.

</details>

## Try it without installing

The [playground](website/README.md) lets you try five layouts in your browser using sample windows. It can't see your desktop or control your apps.

1. [Download the source ZIP](https://github.com/danmartuszewski/tabnax/archive/refs/heads/main.zip), unzip it, and open `website/index.html`.
2. Click **Shore** in the playground. Press <kbd>K</kbd> to switch to the Safari guide.
3. Press <kbd>Space</kbd> to reopen the switcher, then <kbd>J</kbd> to return to Xcode.

For the separate **Key map** prototype, open `design-exploration/key-map.html` in the unzipped project.

## Shortcuts worth trying

| With the switcher open | What happens |
| --- | --- |
| <kbd>/</kbd> | Search by app, window title, or tab title. Try `vsc` for Visual Studio Code, then press <kbd>Return</kbd>. |
| <kbd>↑</kbd> <kbd>↓</kbd> | Preview overlapping windows on your desktop. Press <kbd>Esc</kbd> to go back. |
| <kbd>⌥</kbd> | Restore the highlighted minimized window. Selecting it by letter works too. |
| <kbd>⌘</kbd> <kbd>.</kbd> | Open the window actions menu to minimize, zoom, close, or go full screen. |

To reserve <kbd>F</kbd> for Figma, turn on **Use fixed app letters** in **Settings → App letters**. Add Figma, pick <kbd>F</kbd>, and click **Apply letters**. Enable **Launch assigned apps** if you want the same key to open Figma when it's closed.

## Six ways to switch

Start with **Shore**, the default, or pick a layout in **Settings → Layout**.

![Illustrations of the six layouts. Shore lists items, Key map arranges them on a keyboard, Reel uses an icon strip, Beacons marks windows, Canopy groups columns by app, and Fold expands one group.](website/assets/layouts-diagram.svg)

| Layout | How you switch |
| --- | --- |
| Shore | Scan a compact list with recent windows first. |
| Key map | See each shortcut on a QWERTY keyboard. Search dims the other keys. |
| Reel | Cycle through large icons in a familiar Command–Tab strip. |
| Beacons | Read the letters right beside the windows on your desktop. |
| Canopy | See each app's windows and tabs together in a column. |
| Fold | Type the app's letter to reveal its windows and tabs, then pick one. |

<details>
<summary><strong>Preview themes and customize the switcher</strong></summary>

Choose from six themes in **Settings → Appearance**. Try larger labels, stronger outlines, or a different selection color in the live preview. Under **Layout**, position the switcher on one display or show it on all of them.

See the [native guide](macos/README.md#use-and-settings) for custom letter sets, mouse controls, and shortcut exceptions.

</details>

## Browser connections

Open **Settings → Browser tabs** and click **Set up…** beside your browser. You can include all tabs, just the active browser, or only its front window.

| Browser | Setup |
| --- | --- |
| Arc, Chrome, Edge, Brave | Allow the macOS Automation prompt for each browser. No extension needed. |
| Firefox, Zen | Install the [companion extension](macos/BrowserCompanion/README.md) temporarily. A signed add-on isn't available yet. |
| Safari | Enable the bundled extension. Current releases require Safari's **Allow unsigned extensions** developer setting, which resets when Safari quits. |

Search runs on your Mac. Tabnax excludes private tabs and never reads page contents. It works without an account, analytics, or Screen Recording access. [Privacy and permissions](docs/PRIVACY.md)

## Build and contribute

Tabnax uses Swift 6, AppKit, and SwiftUI. Building from source requires an Apple silicon Mac with macOS 15+ and Xcode with the macOS 26 SDK or newer. Select Xcode's command-line tools, then run these commands from the repository root.

```sh
make build
open macos/build/DerivedData/Build/Products/Debug/Tabnax.app --args --settings
```

<details>
<summary><strong>Development commands and repository guide</strong></summary>

```sh
make dev           # Rebuild and reopen as native source changes
make install       # Build and replace /Applications/Tabnax.app
make dmg           # Package a local test DMG
make website       # Serve the playground at http://127.0.0.1:4173
make check         # Check repository policy, links, and portable tests
make test-core     # Run Swift model tests
make test-quiet    # Run tests that open no windows
make test-native   # Run core and native tests
make test-ui       # Include interactive UI tests
make audit         # Scan candidate files and Git history with Gitleaks
```

Local builds use ad-hoc signing. See the [development guide](docs/DEVELOPMENT.md), [repository map](docs/REPOSITORY.md), [Gitleaks setup](scripts/README.md), and [release process](docs/RELEASING.md).

</details>

Tabnax is still in 0.x. [Reports](https://github.com/danmartuszewski/tabnax/issues/new/choose) about Spaces, full-screen apps, Stage Manager, input utilities, and multiple displays are especially useful. See the [verification notes](macos/VERIFICATION.md) and [contribution guide](CONTRIBUTING.md). Please follow the [security policy](SECURITY.md) for vulnerability reports.

Tabnax is available under the [Apache License 2.0](LICENSE). If you redistribute it, keep the copyright and [NOTICE](NOTICE) attribution and mark files you changed.

[Documentation](docs/README.md) · [Feature overview](docs/PRODUCT.md) · [Changelog](CHANGELOG.md) · [Latest release](https://github.com/danmartuszewski/tabnax/releases/latest)
