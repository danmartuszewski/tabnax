# Tabnax for macOS

A native menu-bar switcher for macOS 15+ on Apple silicon, built with Swift 6, AppKit and SwiftUI. The seven settings panes build on the [settings design](../settings-exploration/README.md). The live preview uses the same native renderer as the real switcher. All six display modes support windows, browser tabs, assigned app launching and explicit search. Shore, Beacons and Reel show a running app only when none of its windows or tabs is listed. Fold and Canopy group windows and tabs under their owning apps. Key map places destinations on their keyboard keys.

## Build and run

Requires Xcode with the macOS 26 SDK or newer, Swift 6, and its macOS command-line tools. The only third-party dependency is [Sparkle](https://sparkle-project.org) 2.10.0 for updates, resolved by Swift Package Manager and pinned in `Package.resolved`; the first build needs network access to fetch it. Debug builds do not start the updater. Shared builds use ad-hoc signing and do not require a certificate named for a particular developer. For an optional local certificate override, see [development signing](../docs/DEVELOPMENT.md#native-development-signing).

```sh
./macos/scripts/build.sh
open macos/build/DerivedData/Build/Products/Debug/Tabnax.app --args --settings
```

Or open `macos/Tabnax.xcodeproj` and run the shared **Tabnax** scheme. `./macos/scripts/build.sh Release` creates the optimized build. Build products stay under `macos/build/`. No installation, login registration or permission grant occurs during a build.

### Automatic rebuild and reload

Double-click **Run Tabnax.command** in this folder, or run this from the project root:

```sh
./macos/scripts/dev.sh
```

Leave that terminal open while testing. Saving native source, package code, app resources or Xcode project changes triggers an incremental Debug build and reopens Settings. Type **r** and press **Enter** to rebuild manually. **Ctrl-C** stops the watcher and leaves the app open. `./macos/scripts/dev.sh --once` builds and reopens once.

This is a full native app restart; saved settings and window size survive. Apply pending label edits before reloading. The development app stays at `macos/build/dev/Tabnax.app`, with separate build output in `macos/build/DevDerivedData/` and diagnostics in `macos/build/dev/build.log`. A build/signature failure leaves the running app intact; a failed launch attempts to restore the previous development bundle. The runner only closes this project's Debug, Release and development app copies, and refuses to launch alongside an unrelated installed copy. It does not install the app, register login items or grant permissions.

Only one runner can be active per project. Build output, Xcode user state and editor temporary files are ignored. Changes saved during a build trigger another build afterward. Changes to the watcher scripts themselves require restarting the command. Browser design HTML is a separate preview; companion-extension changes may still require reloading that extension in its browser.

The app lives in the menu bar. Settings → General shows observed Accessibility and login-item status. Accessibility enables cross-app window discovery, exact focus and the consuming keyboard event tap. Use **Open System Settings**, grant access to the exact app build, then **Retry**; an ad-hoc rebuild may require reopening or reauthorizing the app. Tabnax does not request Screen Recording or additional Input Monitoring. Browser Automation and extension approvals are separate and explained in Browser tabs.

## Use and settings

- **Command–Tab** opens the switcher by default: hold Command, press Tab, then type an address while Command is still held. Command–Tab replaces the macOS app switcher while Tabnax's keyboard capture is active. To keep the macOS switcher, select **Use ⌃⌥ Space** (Control–Option–Space), select **Use ⌘ Tab** to return, or record another non-navigation chord with at least one modifier; recording Command–Tab requires the existing Accessibility permission, while both buttons work before permission is granted. Choose either/left/right modifier sides. Saved settings keep their shortcut; only new installs start on Command–Tab. Press-to-open stays open after release for custom shortcuts. Command–Tab selects the initial highlight on Command release in either behavior, so a single press switches back to the previous window. Hold-to-show keeps the modifiers down while the activation key can be released; releasing the modifiers selects the previous window or a highlight reached by keyboard cycling. Typing or quitting an app disarms release selection; restoring a minimized window preserves it. Wheel movement never arms selection.
- Type a displayed address to select immediately on its final keydown. Escape clears the prefix, then closes; Backspace goes back. A fresh activation chord toggles a latched switcher closed; re-pressing its trigger while the opening modifiers are held cycles. Arrow keys and Tab navigate; Enter selects the highlight in every mode. Closing with the trigger, or by letting go of held keys, returns to the window that was in front before a preview.
- **Command-Q** requests a normal quit of the highlighted app, including the app owning a highlighted window or browser tab. The app can show its usual save prompt or cancel quitting. **Press Option** after opening to restore the highlighted minimized window. Visible windows stay unchanged. An app row or Fold app group restores its most recently used available minimized window, falling back to catalogue order. With Command-Tab, press Option while holding Command, then release Command to select that restored window. Moving the highlight or typing cancels that pending release selection. With the Control-Option-Space shortcut in press-to-open mode, release the opening modifiers first, then press Option; in hold-to-show mode, use a shortcut without Option. A subtle minus badge marks minimized window icons in every layout and app entries that contain minimized windows, including Fold’s collapsed groups. Tooltips and accessibility labels describe the state. Option leaves search text entry alone and does not act on browser tabs or ambiguous overflow groups. Quit still disarms release selection. Selecting a minimized window by its address, click or Enter continues to restore it.
- **General → Windows → Window order** offers **Stable**, **Most recently used** (the default for new installations), **Alphabetical**, and **Window state**. Reel always shows the most recently used window first. Recency lists the current window, then observed recent windows, followed by unknown windows/tabs/app rows in stable order. If Tabnax knows only the current window, the highlight starts on the next available item so Command–Tab can switch on first use. Alphabetical uses app name then natural title order. State puts ordinary targets before other Spaces, minimized windows, hidden apps, and unavailable targets; ties stay stable. Include-minimized/hidden and exclusion settings still apply.
- Ordering is captured when the switcher opens. Metadata, focus previews and catalogue refreshes cannot move its rows or change direct addresses; new targets wait until reopening. App layouts keep groups together, positioned by their first ordered child. With **Most recently used**, Shore is one flat list instead of app groups. Beacons keeps plaques beside windows and shows the remaining targets in traversal order. Cycling and modifier release select the actual highlight. Closed assigned apps retain their direct launch letters but do not occupy invisible cycling stops. Recency remains in memory and records verified foreground windows, never highlight movement or preview activation.
- **Window actions:** use the ellipsis button or **Command–Period (⌘.)** for the highlighted target in any layout, including search. The compact native menu offers Close Window, Minimize Window, Restore Window, Hide/Unhide App, Zoom Window, Toggle Full Screen and Quit App. Unavailable actions explain why in the menu. Close, minimize, zoom and fullscreen require an individual catalogue window; app rows, collapsed Fold groups and browser tabs never redirect those actions to another window. A browser tab may hide/unhide or quit its known owning app. Restore keeps the existing most-recent minimized-child behavior for app rows and Fold groups.
- Opening either the actions or keyboard-help menu keeps the switcher open after the activation modifiers are released, in both hold and press-to-open behavior. Menu arrows, Return, Escape and typing belong to the native menu; Escape closes only the menu. Search retains its insertion point. Subsequent explicit navigation can resume normal selection. The action keeps the exact target captured when the menu opened even if catalogue updates move the highlight. Close dismisses the switcher so the app's usual save/cancel prompt can be used. Other action results appear in the switcher while it remains open. Window support is checked live through public Accessibility controls; unavailable/disabled controls are never replaced by global keystrokes, guessed geometry or another window. **General → Windows → Show window actions menu** controls the button and ⌘. shortcut, defaults to on for new and existing settings, and does not change Command-Q or Option restore. The shortcut only applies inside the switcher and leaves direct letters, plain period, search typing and unrelated modified keys alone.
- Windows, browser tabs and app targets share one switcher. **/** opens explicit search with normal text input/IME handling. Search covers app, title and available browser/window context. Selecting a running app row activates the app without promising a particular window. Fold and Canopy group windows and tabs under app prefixes.
- Search accepts initials and nonconsecutive letters in each app name, title or context field: `vsc` matches Visual Studio Code and `inptrtr` matches InputRouter. Every space-separated term must match; terms never join across fields. Case, accents, character width and formatting separators are normalized. Symbols such as `+` and `#` remain meaningful. Exact, prefix and contiguous matches rank ahead of initials and looser subsequences. Letters must appear in order; search does not correct transposed, substituted or extra letters.
- Strongest matching app groups come first in Shore, Canopy and Fold; items within each group are ranked too. Beacons search uses ranked results directly. Equal scores use the chosen session order. Empty or whitespace-only searches retain the normal unranked search layout. Keyboard navigation and Enter follow the result order. In Key map the results stay on their original keys and the highlight follows their rank. Closed assigned apps stay launchable by their direct letters, but are excluded from search selection because they have no visible row.
- **General → Search → Remember search choices** is off by default, including for existing preferences. Opting in remembers up to 128 recent query/target choices on this Mac and nudges similarly strong matches without changing labels or target identity. Only salted SHA-256 fingerprints are saved, never readable query/title/context history. Fingerprints are a local ranking hint, not encryption. **Clear remembered choices**, turning the setting off, or restoring defaults deletes them and rotates the salt; Undo does not restore deleted history. Search choices in the Settings preview are not recorded.

- Mouse control can be Off, Click to select, or Click + wheel selection. Wheel navigation only changes the highlight over owned switcher content. It ignores momentum, locks trackpad gestures to their starting region and never commits. Beacons uses the bank; Fold separates its app spine and child sheet. Assistive accessibility actions remain available with Mouse Off.
- **General → Mouse & trackpad → Move cursor to selected window** optionally centers the cursor after exact window focus is confirmed. It defaults to off and works independently of mouse control. Previewing highlights, cancelling, app-only activation and browser-tab selections leave the cursor alone.
- **Letters** offers right/left/both-hand orders, All letters, or 6–26 unique letters, reordering, Remove I/O and **Restore default order**. Choose stable labels, name initials first, or pairs, and physical US positions or typed characters. Manage persistent app assignments in **App letters**. **Reset letter assignments…** remains available for automatic and session letters. Letters and App letters share a draft; navigation keeps it intact, and Apply/Discard remains visible on every pane while changes are pending. Other preferences save immediately, with bounded Undo.
- **App letters** offers persistent, optional app assignments. Turn on **Use fixed app letters**, choose **Add application…**, then choose its letter from the app’s row and **Apply letters**. Letters can use A–Z outside the window alphabet; the current overflow key and letters already assigned to another app are unavailable. Fixed letters take priority over automatic app labels and also provide Fold and Canopy’s app prefixes. Automatic assignments skip those reserved keys even with **All letters** selected or while the assigned app is closed. Applying changes replaces conflicting automatic app letters, and resetting session letters preserves fixed app reservations. Flat modes allocate one shared set of addresses across apps, windows and tabs. Fold and Canopy share a separate set of app prefixes and child letters.
- **Launch assigned apps when they aren’t running** is a separate opt-in. Press an assigned letter to launch the app. Key map also shows a dimmed key you can click when it has a launch arrow. With launching off, the app letter stays reserved. Turning off fixed letters preserves your assignments for later. Missing apps remain unavailable. The preview never launches anything.
- **Layout** has a picture for each layout. It uses one display choice across modes and remembers the nine-position anchor and inset separately for every mode. Resetting a mode’s position preserves the shared display choice. Its illustrated desktop updates immediately using the real panel's placement calculation; the diagram's Main/External displays are examples, not a screen capture. Placement freezes when opening and stays within usable bounds. Beacons’ plaques follow their windows; its bank uses the chosen position.
- **Layout → Show simultaneously on every display** is opt-in. All copies share targets, direct letters, window order, query/prefix, highlight, actions, theme and per-mode placement. The existing Show on choice sets initial keyboard focus; clicking another copy transfers the native editor, finishing any composition and preserving committed text and selection. Smaller screens clamp and wrap the same layout within their usable bounds. Beacons repeats its complete target bank and shows each spatial plaque only once, clear of all banks. One desktop spotlight controller serves the session. Display connection/removal, resolution changes and wake dismiss every copy; reopen to use the current screens. Settings previews remain single.
- Appearance provides Graphite, Tabnax, Sage, Iris, Frosted Glass and macOS Glass themes. The theme cards update the native preview immediately, save automatically and retain separate light/dark key and selection colors per theme. System/Light/Dark controls both Settings and the switcher. Frosted Glass uses native desktop blur; macOS Glass uses native Liquid Glass on macOS 26+, with frosted glass on earlier macOS. Reduce Transparency or Increase Contrast uses solid surfaces, while keys and selection remain readable. Scoped color resets, larger labels and stronger outlines are available. No custom animation is added.
- **Appearance → Desktop spotlight** brings the highlighted desktop window above overlapping windows, then outlines it and dims the surrounding desktop. The highlight moves immediately. Tabnax waits 50 ms before raising a preview so you can cycle past windows without bringing each one forward. Confirming a selection skips this wait. Preview activation does not change Tabnax's recent-window history; Escape returns to the original window, while Enter or the activation-modifier release selects the highlighted window. It starts enabled at **75% dimming opacity**, with animation enabled and the saved fast transition speed. Existing preferences are preserved. **Animate window transitions** adds a soft dim-and-reveal effect, enabled by default. The **Slow–Fast** slider controls its speed; **Try animation** plays it on the fictional example. macOS Reduce Motion disables the animation. The desktop stays dimmed between highlights, and interrupted transitions stop immediately. Turn Desktop spotlight off to disable both preview activation and dimming, or adjust dimming from **0%** (outline only) to **100%**; turning it off preserves the saved opacity. The example uses fictional windows and updates as you adjust the slider. The overlay stays below the switcher and Beacons plaques, passes mouse input through, spans displays, and disappears on selection or dismissal. It uses existing Accessibility access without screen capture. Minimized, hidden, off-Space, and unavailable windows are not previewed; selecting them uses the normal restore/focus behavior. Browser tabs and app groups have no single desktop window to preview.
- **Desktop spotlight → Focus → Switcher only** dims every display uniformly while leaving the switcher visible. Browsing does not raise or activate windows; only confirming a selection brings its target forward. This mode has its own saved dimming opacity, initially **75%**, independent of Selected window mode.

- General contains the activation shortcut, mouse control, window inclusion and a separate Startup section with **Launch at login** through `SMAppService`. The checkbox and approval status come from macOS, including changes made in System Settings. Enabling retries a missing app registration through Launch Services, and both enable and disable verify the resulting system state before saving. Registration errors preserve the working preference and appear beside the control; Open Login Items and Refresh status remain available. Browser tabs contains only browser inclusion, ranges and connections.

Settings preserves malformed or newer-version saved data instead of overwriting it. Older mode/alphabet/shortcut preferences migrate without silently changing a custom order; existing settings load with app letters and launching off. Restores and Undo do not grant/revoke OS permissions, recreate windows or restore closed tabs. Window/tab session pins last only for the target’s current lifetime; app assignments persist by bundle identity across relaunches.

## Dedicated search shortcut

General → **Open in search** offers a separate **Enable search shortcut** control. It is off for new and migrated settings; the suggested chord is **Control–Shift–Space**. The main activation shortcut remains independent. Record either chord, choose its modifier side, or reset only the search chord. Disabling retains the saved chord; Restore defaults turns the feature off. Invalid recordings and overlapping shortcuts leave saved settings unchanged and show the reason. Either-side conflicts with left/right for the same key and modifiers; distinct left-only and right-only chords can coexist. Recording suspends both activation paths.

The search shortcut opens the current layout with the native text field focused. It always stays open after modifier release, regardless of **Hold to show** or **Swap instantly on tap**, and never silently selects the previous target. From an open direct-address view it enters search in the same session, preserving frozen ordering and addresses. When already searching it refocuses the editor without clearing the query, changing the highlight or resetting composition; trigger autorepeat does nothing. Type normal text, use arrows/Tab to choose a result, and press Enter to select. Escape first exits search, then closes the switcher. This behavior applies to all six layouts.

Both chords respect foreground shortcut exceptions and Secure Input fallback eligibility. Eligible either-side chords get separate Carbon registrations; Command–Tab and side-specific chords require the event tap. Other apps can reserve shortcuts, so choose a different chord if macOS cannot register its fallback. The fallback keeps search latched open and its native editor handles text/IME input. Keys arriving at the tap before the first search frame are queued for that editor rather than leaking to the previous app or becoming direct addresses.

Shift-only printable chords (including Shift–Space) are rejected for both shortcuts; Shift with a function key is allowed. On loading an older document that saved an unsafe Shift-only main chord, Tabnax replaces only its key/modifier combination with **Control–Option–Space**, preserving hold/latch, modifier side and unrelated preferences. Settings remain editable. If that recovery overlaps an enabled search shortcut, search is disabled until a distinct chord is chosen.

## Browsers

| Browser | Connection |
| --- | --- |
| Arc, Chrome, Edge, Brave | Built-in Apple-event adapters; Set up requests browser-specific Automation approval |
| Zen, Firefox | Shared companion extension and native messaging host; Set up registers this app’s host and opens its local installation guide |
| Safari | Embedded Safari web extension; Set up opens Safari’s extension preferences |

Automatic discovery checks installed/running browsers and existing approvals without granting anything. Use all available browsers or select a subset; filter tabs to all, the active browser, or its active window. Disabling browser tabs removes them from the shared view; windows and app targets remain available. Connection status is observed from the running adapter/companion, never inferred from a checked preference.

Private tabs are excluded. The companion asks for `tabs` and `nativeMessaging`, with no content scripts, page contents, history, profile-database access or remote debugging. The bridge uses bounded, length-prefixed JSON over a same-user Unix socket. Writes run off the UI thread with bounded backpressure. Exact tab IDs and browser/connection lifetimes are checked before selection; focus must be confirmed afterward.

**Development setup:** Firefox/Zen’s companion is currently source, with temporary installation described in [SETUP.html](BrowserCompanion/SETUP.html). Permanent Firefox/Zen installation requires a signed add-on. Safari development builds require Safari’s extension approval and may require its unsigned-extension development setting. Production signing and browser-store publication have not been performed. Selecting a browser cannot bypass browser-owned consent or these distribution requirements.

## Six modes

The [interface cleanup review](verification/ui-cleanup/README.md) records the element-by-element decisions, layout improvements, native macOS choices and verification. The switcher keeps layout descriptions in Settings, offers compact Search/Done and shortcut help, and sizes itself around its initial content.

| Mode | Windows | Browser tabs |
| --- | --- | --- |
| Shore | Narrow direct-address index | Flat tab list |
| Beacons | Conservative window plaques plus fallback bank | Flat tab list in the bank |
| Canopy | App columns with full addresses | Browser/window context groups |
| Fold | App prefix → local child letter; singleton apps select directly | Tabs join their owning app’s family |
| Reel | Large icons, always most recently used first; the highlighted title sits below | Same strip, after windows with history |
| [Key map](../website/assets/native/mode-keymap.png) | Fixed QWERTY positions with extra rows below for longer addresses | Shares the same keys and extra rows |

Choose **Settings → Layout → Key map** or **Switcher Style → Key map** in the menu bar. Your activation shortcut, previous-window highlight and letter assignments carry over. Choose a hand or customize your alphabet in **Letters**. The diagram always uses QWERTY positions. If you type using a different keyboard layout, physical-key interpretation keeps the diagram aligned with the key locations.

By default, an assigned app with one visible window uses its letter for that window. With several windows, hover over the numbered app key to see the individual window keys.

If windows spill below the keyboard, turn on **Ignore app letters in Key map** under **Layout** or **App letters**. The count shows how many windows fit on the keyboard. Windows get keys first, followed by tabs and apps without listed windows. Closed apps and their launch shortcuts disappear from Key map. Other layouts keep your assignments. Turn the option off to use them again in Key map.

Choose **Keyboard width** in **Settings → Layout → Key map**. The choice leaves your preferred letter order and app assignments intact.

- **Always show both hands** keeps all 26 letters in the same positions. Empty keys stay dim and arrow navigation skips them. Assigned app letters outside your preferred hand appear on their keys.
- **Expand when full** is the default when you ignore app letters. The right-hand preset fits ten windows, for example. The eleventh gets a key on the left. When everything fits again, the next opening returns to the smaller keyboard.
- **Follow letter preset** is the default when you keep app letters. Only the selected keys are used on the keyboard. Other shortcuts appear below it.

With all 26 letters selected, the keyboard already spans both hands. In automatic mode, windows fill your preferred keys first at either width. With more than 26 destinations, the last key starts longer shortcuts.

Press a letter to switch immediately. Left and Right walk the occupied keys in reading order. Up and Down move to the nearest key in the next occupied row. Tab and wheel selection follow **General → Window order**. Press **/** to search in place, then use Up, Down or Tab to follow the ranked results and Return to choose. The caption shows the full title of the highlighted window.

See [MODE-COVERAGE.md](MODE-COVERAGE.md) for the detailed contract. No mode switch resets label allocation.

## Identity and bounded work

Stable labels prefer the app’s first letter, then other name initials and letters, then the configured letter order. Apps only get a row when they have no listed window or tab, so windows and tabs get the short letters in flat layouts; fixed app assignments take priority over both. Allocated letters stay unchanged when names or catalogue order change. This applies to all six layouts, including existing Stable settings. The explicit pair policy still uses two-letter combinations in flat layouts.

Window identities use exact AX handles within process launch lifetimes. The shared and grouped label books assign letters before visibility filters and hold closed labels until reset. Key map with **Ignore app letters** uses a separate book after filtering. It reuses freed keys on the next opening. All layouts freeze label meanings while the switcher is open.

Display connection and disconnection dismiss the switcher and refresh discovery and geometry without resetting identities or letter assignments. Work started against the previous display arrangement is discarded. If the same target temporarily disappears from the catalogue, its held shortcut is restored when it returns instead of consuming another code.

Stable labels use a spare A–Z letter outside the configured alphabet for overflow when one is available, with a four-character bound. With all 26 letters selected, the last letter is the overflow prefix. Pair policy offers `alphabet count²` addresses before the book's overall capacity limit. Fixed app letters must not collide with an overflow prefix or pair prefix. Fold and Canopy combine an app prefix and child code, collapsing single-child families to the app prefix. Exhaustion retains unaddressed targets for search/click/navigation. Resetting letters in either grouped mode resets their shared grouped allocation; other modes reset the flat pool. Fixed app assignments survive either reset.

Three bounded AX discovery workers and a serial observer-registration worker coalesce refreshes. Public geometry is read on discovery workers; uncertain Beacons visibility uses the bank. A separate focus queue checks exact focused AX identity after activation and permits one guarded repair. New input or conflicting activation cancels pending follow-up work; already-sent OS actions cannot be retracted. No periodic desktop polling, private WindowServer APIs or window-image capture is used.

AX support, modal windows, Spaces/full-screen, Stage Manager, physical input utilities and hardware display arrangements still require broader compatibility checks. Measured and unverified conditions are separated in [VERIFICATION.md](VERIFICATION.md).

## Tests and diagnostics

```sh
./macos/scripts/test.sh
./macos/scripts/test.sh --quiet
./macos/scripts/test.sh --ui
node macos/BrowserCompanion/tests/companion.test.cjs
node macos/BrowserCompanion/tests/safari-port.test.cjs

macos/build/DerivedData/Build/Products/Debug/Tabnax.app/Contents/MacOS/Tabnax --diagnostics

macos/build/NativeTestDerivedData/Build/Products/Debug/Tabnax.app/Contents/MacOS/Tabnax \
  --test-domain pl.tabnax.tests.fixture \
  --verify-fixture \
  "$PWD/macos/build/NativeTestDerivedData/Build/Products/Debug/TabnaxFixture.app/Contents/MacOS/TabnaxFixture" \
  "$PWD/macos/build/settings-integration-results.json"
```

The fixture harness is Debug-only and changes only its controlled, identical-title test windows. Its independent `NSWindow.isKeyWindow` report confirms actual focus. An untrusted XCTest launch context skips that integration test; the direct executable can have different existing trust. Neither test changes TCC. XCUITest settings/preview tests use isolated preferences and the separate `pl.tabnax.Tabnax.UITesting` app identity under `build/UIDerivedData`, so development copies can stay open. They do not switch real browser tabs.

After correcting a UI failure, rerun the complete `make test-ui` gate. The CI workflow also offers a manual `run_ui` input for a dedicated self-hosted Apple silicon runner labelled `tabnax-ui`. That runner requires a signed-in, unlocked desktop and existing permissions for Xcode UI automation; it should not share an interactive user's desktop or another UI test run. Ordinary hosted CI continues to run portable and native tests. Adding the workflow does not provision a desktop runner or grant permissions.

Native verification builds both the fixture and test host in `build/NativeTestDerivedData` under the separate `pl.tabnax.Tabnax.NativeTesting` identity. Its SwiftPM scratch directory and module caches are separate from `make test-core`. Managed build/test/development scripts hold advisory locks for their build directories and reject competing operations; direct `xcodebuild` commands must also use separate directories or the `scripts/build_lock.py` wrapper. Normal launches retain an OS instance lease for the app session and activate an already-running copy instead of starting a second input capture. Demo, render and XCTest launches remain independent.

Each `test.sh` run retains complete console logs, explicit `.xcresult` bundles, test counts/skips/runtime warnings and a metadata manifest in a unique folder under `build/verification/`. The manifest records the source revision, dirty state, content fingerprint, toolchain and executable SHA-256/UUID. A source change during the run prevents reporting it as a current passing result. Failed native/UI runs also retain the app and fixture bundles for symbolication. CI uploads this evidence even when verification fails. `./macos/scripts/test.sh --sanitizers` enables Address Sanitizer for native tests, including repeated startup.

Use **Troubleshooting → Export diagnostics…** to save a local JSON report containing app/build information, an executable fingerprint, a bounded excerpt of the subsystem's recent unified logs, and the newest Tabnax crash reports. Missing access, timeout and truncation are recorded explicitly. No settings are included or changed. The command-line equivalent is `Tabnax.app/Contents/MacOS/Tabnax --diagnostics-output /path/to/report.json`; the existing `--diagnostics` trust summary remains available. Startup milestones are recorded before and after app initialization to help correlate a future launch failure.

To try Key map with assigned apps without controlling live windows, open the interactive sample. J activates Safari and outlines its windows, K selects the only Notes window, and L simulates launching Mail. Press Escape to close the sample.

```sh
open -n macos/build/DerivedData/Build/Products/Debug/Tabnax.app --args \
  --demo --mode keymap --preview-app-letters --test-domain pl.tabnax.tests.keymap
```

Add `--ignore-app-letters` to free the ten preferred keys for windows and `--preview-overflow` to start with 14 windows. Press Backspace to switch between 10 and 14 windows. Add `--always-show-both-hands` to keep the keyboard fixed. The same ten keys stay in place as the other four fill and empty.

Own-view render commands use isolated settings and do not capture the screen:

```sh
macos/build/DerivedData/Build/Products/Debug/Tabnax.app/Contents/MacOS/Tabnax \
  --render-settings /absolute/settings.png --pane 3
macos/build/DerivedData/Build/Products/Debug/Tabnax.app/Contents/MacOS/Tabnax \
  --render-preview /absolute/fold.png --mode fold --theme tabnax --appearance dark
macos/build/DerivedData/Build/Products/Debug/Tabnax.app/Contents/MacOS/Tabnax \
  --render-preview /absolute/keymap.png --mode keymap --preview-overflow --prefix z
```

Pane IDs are General 0, Letters 1, Layout 2, Appearance 3, Browser tabs 4, App letters 5 and Hidden 6. IDs remain stable independently of toolbar order. Optional flags: `--compact`, `--label-size extraLarge`, `--prefix k`, `--search preview`. Settings renders also accept `--anchor topCenter`, `--inset 12`, `--display main`, `--preview-tabs`, `--preview-launcher`, and `--settings-tone dark`. The launcher flag seeds sample app assignments only in isolated render preferences. These render runs use isolated preferences. The `design-exploration/` directory preserves historical designs with current fictional sample branding. Original native review artifacts are under `verification/settings/`; the design refinement is under `verification/settings-polish/` with its [review](verification/SETTINGS-POLISH.md).

Glass render flags are `--theme glass` and `--theme liquidGlass`. Own-view PNG exports use the theme's opaque palette because AppKit's offscreen cache does not include the live Liquid Glass compositor. The actual switcher and Settings preview retain the selected native material. The [layout and theme review](verification/theme-layout-review/README.md) records the separate six-layout reviews and verification.

## Source and distribution

`Tabnax/` contains lifecycle, input, AX/browser adapters and native UI. `Packages/TabnaxCore/` contains pure settings/selection/theme/navigation models. `BrowserCompanion/` contains Gecko companion source and protocol tests. `SafariCompanion/` is embedded as an extension target. `TabnaxTests/`, `TabnaxUITests/` and `Fixtures/` cover native contracts and controlled integration.

Release targets arm64/macOS 15 with hardened-runtime configuration. The main app needs cross-app Accessibility and the Automation entitlement; Safari has a separate sandboxed extension with a narrow local-IPC exception. Current builds are ad-hoc signed local artifacts, not Developer ID signed/notarized releases. A real release needs owner-provided signing, notarization/stapling, clean-download and signed-update testing, plus signed companion distribution. Signed releases come only from the release workflow; see [releasing](../docs/RELEASING.md).

## Hidden items and shortcut exceptions

**Settings → Hidden** has independent lists for excluded apps, title rules, and foreground shortcut exceptions. Choose an installed `.app` to read its bundle identity, or enter a bundle ID directly for a closed or uninstalled app. IDs match exactly and case-sensitively; app display names and paths are not matching keys. Saved rules remain when apps quit, move or are uninstalled. Apps without bundle IDs can use all-app title rules, but cannot use app exclusions or shortcut exceptions.

App exclusions remove all of that app’s native windows, browser tabs, app rows and direct launch targets. Title rules remove individual native-window and browser-tab targets only. They never remove app rows or other windows because an app has one matching title. A browser tab is matched against its own title; native browser-window titles do not propagate to tabs because the catalogue does not have an exact cross-protocol window identity. You can scope a title rule to one bundle ID or leave the ID empty for all apps.

| Title matching | Semantics |
| --- | --- |
| Contains | Literal text anywhere in the title. |
| Equals | Literal text matching the complete title. |
| Wildcard | Complete-title match. `*` matches zero or more characters, `?` one character. `\*`, `\?` and `\\` match a literal star, question mark and backslash. Other punctuation is literal; no regular expressions or bracket classes. |

All three title modes compare Unicode lowercase text, keeping spaces, accents and punctuation significant. Wildcards count Swift `Character` values (grapheme clusters) after lowercasing. Patterns are not trimmed. Empty/whitespace-only patterns, control characters, patterns longer than 256 characters, invalid bundle IDs and unsupported/trailing wildcard escapes cannot be saved. `*` intentionally matches every title in its scope. A malformed saved rule is ignored independently; valid siblings and unrelated settings survive. Existing schema-v1 settings without these fields start with empty lists.

**Foreground shortcut exceptions** let VMs, remote desktops and games receive the original activation shortcuts without hiding their targets. The consuming event tap passes the complete key sequence. Carbon fallback registration is released while an exception app is foreground and restored after leaving it, once the trigger key is physically up. Command–Tab remains tap-only. Shortcut recording still captures the chosen chord; the menu can open the switcher explicitly. Foreground tracking samples `NSWorkspace.frontmostApplication`, keeps the last external identity across Tabnax’s own panels, and ignores spotlight preview activations. It does not use recent-window history or the highlighted target as the foreground identity.

Changes save immediately, dismiss an existing live switcher, refresh the settings preview, and support Undo. Restore defaults clears all three lists. Every layout, search, navigation and spotlight uses the filtered catalogue; queued native focus checks reject excluded identities. Rules are applied **after** label mapping and owner resolution, preserving stable direct addresses and reservations. A live title change that begins matching a rule removes the target even from an already-open session; removing a rule restores the same live target’s address on the next opening. Exclusions are visibility preferences, not a mechanism for preventing normal app activation or access to content.
