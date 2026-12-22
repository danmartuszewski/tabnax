# Log-driven reliability improvements — 30 September 2026

The review covered sixteen retained verification logs (six empty) and the September 24 XCTest-hosted startup crash. Changes are applied sequentially and checked before proceeding. No saved user preferences, permission grants, installed app copies, or commits are changed.

## Completed checks

| Change | Evidence |
| --- | --- |
| Baseline | Fresh isolated Debug build; 155 native tests passed, one Accessibility-dependent skip; 127 core tests passed; 14 script tests passed. |
| Startup regression | Six ordinary subprocess launches with valid/malformed isolated preferences passed after an incremental build. Six more passed after a clean Address Sanitizer build. Native host startup remains covered by XCTest. |
| Self-targeted AX boundary | Assertions at focus, verification/repair, actions and menu inspection; worker-submission regression passed without requiring Accessibility. Full native suite: 157 passed, one Accessibility-dependent skip, zero failures. |
| UI reliability | Stable control identifiers, full-viewport scrolling checks and clear failure attachments. The complete rerun passed all 26 tests with zero failures/skips after correcting an existing test's conflicting-chord setup. Portable checks and workflow YAML parsing passed. |
| Build and launch isolation | Separated native verification identity/directories/caches and advisory build locks. Explicit arm64 execution corrected a mixed-architecture XCTest runner failure exposed by the new scratch directory. Standard gate: 127 core passed; 158 native passed, one Accessibility-dependent skip; 17 script tests passed. OS instance lease contention/release/symlink checks passed. Restart handoff additionally waits for the previous process to exit before acquiring the lease. |
| Retained diagnostics | Standard runner retained full logs, explicit result bundle, source/build fingerprints and counts: 161 native passed, one Accessibility-dependent skip; 127 core passed; 19 script tests passed. Real CLI export completed with available unified logs, one existing crash report and an executable SHA-256 fingerprint. Restart handoff regression passed. |
| Appearance callbacks and path decoding | Bounded UTF-8 process-path decoding replaced the deprecated initializer. Deferred color callbacks passed coalescing, cancellation, stale-theme/tone/reset and Undo checks. The first appearance UI rerun passed but retained the publishing warning; symbolicated runtime backtraces identified the Light/Dark/System segmented picker. Deferring that binding's save removed the warning in a targeted UI rerun, which passed with no runtime warnings. |
| Final complete gate | `make test-ui`: 127 core tests passed; 165 native tests passed, one Accessibility-dependent skip; all 26 UI tests passed with zero failures/skips/runtime warnings. The retained manifest reports `passed` and no source change during the run. `make check` passed, including 19 macOS script tests and four repository tests. A separate Release build passed strict recursive signature verification, including the Safari extension and Sparkle updater. |

The September 24 `EXC_BAD_ACCESS` did not reproduce. These results do not prove whether its cause was stale build products, memory corruption, or a compiler issue. No speculative change to `LabelSession` storage was made.

The final native run still reports the baseline main-thread responsiveness warning and a priority inversion in `ModePresenter`. These remain investigation items; passing tests do not establish that they are harmless. Exact-window integration still skips when the XCTest app lacks existing Accessibility trust. The optional UI CI job requires a separately configured desktop runner; this change does not provision one or demonstrate a remote CI run.

Local console logs and summaries are under `macos/build/log-review/`. They are generated evidence and are excluded from publication.

Final complete-gate evidence: `macos/build/verification/20260930T084435Z-411d07c6/`, including `metadata.json`, native/UI `.xcresult` bundles, summaries and full logs. Release build and signature logs are in `macos/build/log-review/final-release.log` and `final-release-signature.log`.
