# Key map for Tabnax

[Open the interactive prototype](key-map.html) in a desktop browser. It works offline and uses sample windows. The Research links open the original papers.

The [native layout](../website/assets/native/mode-keymap.png) is available in **Settings → Layout → Key map**. It uses the configured activation shortcut and the shared address pool. The Shift simulation and speed test below are specific to the browser prototype.

**Recommendation.** Keep quick return for two-window work. For a third or fourth destination, show each window on its physical key. Once you know the key, skip the display altogether. Test this as an optional view for people who switch repeatedly among the same windows.

## Try one real switching pattern

Start in `App.tsx`. Press **K** for the live preview, **Shift + L** for server logs and **Shift + J** to return to the editor. Tap **Shift** to go straight back to the logs. Hold **Shift** to look up a key and release it to choose the highlight. **Space** opens the panel without holding anything.

Then try **/** and type **Safari**. The two Safari windows stay in their slots. Use **↓** and **Enter** to choose one. **Esc** backs out. Change the count from 6 to 14. The empty keys fill up, then a separate strip offers **Z J**, **Z K**, **Z L** and **Z U** in the right-hand preset.

The browser uses Shift as a substitute for the system shortcut. Keep Tabnax’s configured trigger in the native app. The example deliberately puts editor, preview and logs next to one another. Real allocations depend on settings, names, pins and address history.

## What the evidence supports

| Question | Finding | Design implication |
| --- | --- | --- |
| Is repeated switching common enough to design for? | Nine participants made 45,377 manual switches. On average, 35.1% of their windows accounted for 80% of switches. [Tak et al., INTERACT 2009, §3](https://dl.ifip.org/db/conf/interact/interact2009-2/TakCHAGS09.pdf#page=5) | Give frequently revisited windows places people can learn. The small observational sample cannot tell us the ideal number of slots. |
| Should a target move to the front? | In a separate icon-clicking task, selection averaged 1.2 s with fixed locations and 1.3 s with recency ordering. Fixed and frequency ordering did not differ significantly. [Tak et al., §5.1](https://dl.ifip.org/db/conf/interact/interact2009-2/TakCHAGS09.pdf#page=9) | Preserve positions. Use the recent list as a comparison. The measured difference applies to a mouse task. |
| Is there a good reason to keep recency? | In a 15-window experiment, the previous target took 0.9 s on average with keyboard Alt+Tab. Cycling cost grew with distance. Across targets, fixed app zones with thumbnails averaged 1.2 s versus 2.1 s for Alt+Tab. The zones had a dedicated mouse button. [Tak et al., INTERACT 2011, §6](https://dl.ifip.org/db/conf/interact/interact2011-1/TakSGC11.pdf#page=13) | Use recency for the initial highlight and tap-to-return. A stable app grouping is also worth considering when one app owns many windows. Those timings cannot predict Tabnax performance. |
| Why a keyboard shape? | In KeyMap, 98 people completed the main analysis and 65 returned for follow-up. At follow-up, median recall was 10 of 13 practiced shortcuts with a keyboard versus 5.5 with ExposeHK menus. Overall selection time did not differ significantly. [Lewis et al., CHI 2020, figs. 5–7](https://gregdeon.com/files/lewis-2020-CHI-keymap.pdf#page=6) | The strongest case is learning shortcuts. A rotating set of window titles may be harder to learn than persistent commands. |

Two related designs shaped the prototype. The [Hotkey Palette](https://direction.bordeaux.inria.fr/~roussel/publications/2014-IHM-hotkey-palette.pdf) put user-chosen windows and documents on an on-screen keyboard. It provides a design precedent. [StencilMaps](https://hci.cs.umanitoba.ca/Publications/details/stencilmaps-and-ephemeralmaps-spatially-stable-interfaces-that-highlight-co) showed how highlighting a subset in place can help early identification, with a possible cost to learning. Here, only explicit search or a prefix dims other keys.

## How to read your results

Choose **Speed test** and use one input method. Each layout gets eight selections from the same ten windows. The first pass randomizes the layout order. The second reverses it with a new set of prompts. Every block starts from the same history and avoids immediate returns. Time runs from presenting a prompt to the correct choice, including corrections. A prompt with any wrong choice counts once as a miss.

* **Fixed list vs. recent list** isolates the effect of reordering. Both keep the same letters.
* **Key map vs. fixed list** tests whether the larger keyboard view earns its space. If the list is as fast and accurate across repeated runs, keep the smaller list.
* **Check recall** hides the panel. Its score measures what you learned across all three views. It cannot attribute recall to one view because the letters carry over.

Treat these as personal comparisons. Titles are short, reading the prompt takes time, and target sizes differ. To test a native default, assign comparable unfamiliar window sets to different layouts, rotate those assignments across users, then measure later recall, wrong-window activations, and time from shortcut to confirmed focus. Report quick returns separately. A convincing win would be faster repeated non-return switches without more errors, or more successful jumps before the panel appears.

## Fit with the app

[Lattice](proposals/mouseless.md) placed targets in allocation order. Here the stagger, neighboring keys and home-key mark match the hand. The prototype follows the right and left [hand presets](../macos/Packages/TabnaxCore/Sources/TabnaxCore/Settings.swift) and the [flat address pool](../macos/Packages/TabnaxCore/Sources/TabnaxCore/LabelSession.swift). It uses the current [overflow rule](../macos/Packages/TabnaxCore/Sources/TabnaxCore/Selection.swift), so P remains available on the right.

For long titles, many tabs or a keyboard that does not match the diagram, prefer [Shore, Canopy, Fold or search](../macos/MODE-COVERAGE.md). The prototype covers physical QWERTY windows only. It never reads the desktop, captures global keys or changes native settings.
