# Implementation plan: Recorder for Claude Code (POC)

## Context
`VadLogan/recorder-ai` is empty. This plan turns the requirements doc ("POC and MVP Requirements: macOS Recorder for Claude Code", 4 Dec 2026) and the design canvas
(https://claude.ai/artifact/DT3tGJpuj2ro8PhqFDA83n) into a buildable POC: a local, open-source macOS menu bar app that records a chosen part of the screen + voice + clicks, writes a versioned package, and a Claude Code plugin (MCP server + skill) that hands the package to the agent via `/recorder:last` and `/recorder:list`.
Goal of the POC: the end-to-end scenario works on 10 fixed real tasks (record → stop → skill → task done, verified with unit tests).

## Repository layout (monorepo)
```
app/                 Swift macOS app (XcodeGen project.yml → Recorder.xcodeproj, not committed)
  Sources/App/         MenuBarExtra, AppState, windows
  Sources/Onboarding/  welcome, permissions, model picker, plugin install (canvas row 1)
  Sources/Capture/     area picker overlay, ScreenCaptureKit stream, HUD (rows 3–4)
  Sources/Input/       listen-only CGEventTap: clicks + cursor samples
  Sources/Transcription/ WhisperKit wrapper, model catalogue + installer
  Sources/Processing/  key frames, package writer, token estimator
  Sources/Library/     recordings store, Recordings window, Settings (rows 5–6)
  Tests/               unit tests (package writer, token math, geometry, store)
mcp/                 TypeScript MCP server (Bun), compiled with `bun build --compile`
  src/server.ts  src/package.ts (zod schema)  src/tools/*.ts  test/
plugin/              Claude Code plugin published from this repo (marketplace)
  .claude-plugin/plugin.json  .claude-plugin/marketplace.json  .mcp.json
  skills/last/SKILL.md  skills/list/SKILL.md
schema/              package-v1.schema.json + fixtures/sample-recording/ (golden package)
eval/                10 POC tasks, runbook, results table
docs/                architecture.md, package-format.md, privacy.md
.github/workflows/   ci.yml (macos-15: xcodebuild test; ubuntu: bun test)
```

## Contract: package format v1 (`schemaVersion: 1`)
Location: `~/Library/Application Support/Recorder/recordings/<id>/` (id = ULID, sortable by time).
```
manifest.json   schemaVersion, id, title, createdAt, durationSec, status (processing|ready|failed),
                capture {mode: screen|window|area, rect, displayScale, frameSize},
                transcription {model, language}, counts {frames, clicks, words}, tokenEstimate
video.mp4       H.264, capture area only, 30 fps (playback in Recordings window)
transcript.json [{start, end, text}]                     segment timestamps
clicks.json     [{t, x, y, button}]  x,y relative to capture area; clicks outside the area dropped
cursor.json     [{t, x, y}] sampled at 10 Hz, area-relative
frames.json     [{file, t, reason: interval|click|scene}] + frames/NNNN.jpg (long side ≤ 1280)
```
Rules: the app writes into `.<id>.partial/` and renames it when the package is complete, so the MCP server never sees a half-written package. The MCP server lists only `status: ready`. A newer major `schemaVersion` gets a clear "update the plugin" error. Unknown fields are ignored, so old servers keep working.
The JSON Schema lives in `schema/`. Swift `Codable` types and TS `zod` types are written by hand against it. Both test suites validate `schema/fixtures/sample-recording`.

## Swift app (macOS 15+, SwiftUI + AppKit, no Dock icon: `LSUIElement`)
1. **Menu bar** (`MenuBarExtra`, canvas 2.1–2.3): first-run hint, Start Recording, 3 latest, Show All, Settings, Quit. While recording: red dot + timer coloured by length, Stop, Discard.
2. **Onboarding** (1.1–1.4): permission rows with live status via `CGPreflightScreenCaptureAccess`, `AVCaptureDevice.authorizationStatus(.audio)` and `AXIsProcessTrusted`. Each row has an "Open System Settings" deep link; Continue stays disabled until all three are granted. Then the model picker and download: base.en is preselected when the language is English; for any other language the picker recommends large-v3 turbo (the canvas shows the Ukrainian state). Then the two copyable plugin commands:
   ```
   /plugin marketplace add VadLogan/recorder-ai
   /plugin install recorder@recorder-ai
   ```
   The canvas (1.4) shows a `[MARKETPLACE]` placeholder and only the install line; it needs both lines.
3. **Area picker** (3.1–3.5): one borderless `NSPanel` per display at `.screenSaver` level that dims outside the frame.
   - Default on first open: a centred 800×500 frame. Later opens reuse the last mode and area (stored in UserDefaults).
   - Edge handles resize one axis and corner handles resize both. Dragging inside the frame moves it. A minimum size of 320×200 is an assumption.
   - The capture bar has the mode selector (Whole screen / Window / Area), editable W and H fields, a live tokens-per-minute rate, Cancel/Esc and Record.
   - Window mode highlights the window under the pointer and uses `SCContentFilter(desktopIndependentWindow:)`, so the recording follows the window.
4. **Recording** (`Capture/Recorder.swift`):
   - `SCStream` with `sourceRect` set to the area and `captureMicrophone = true` (macOS 15). Output goes to `AVAssetWriter` (video + audio).
   - The area is locked during recording, shown by a red frame and a label with the timer and size. The panel ignores mouse events so the screen stays usable.
   - The app's own windows (HUD, frame, label) are excluded from capture with `SCContentFilter(excludingWindows:)`.
   - HUD (4.1–4.2): timer white / yellow after 5 min / red after 10 min, with a text warning beside the colour; mic level; projected tokens labelled "cost of handing over the recording"; click count; Stop.
5. **Input** (`Input/InputRecorder.swift`): a global `NSEvent` monitor for mouse-down events plus a 10 Hz cursor sampler. Points are converted to area coordinates and anything outside the area is dropped. No keyboard events, by design.
   - A global monitor was chosen over a `CGEventTap` because Apple documents that only key events need Accessibility; mouse events don't. It also never sees clicks on the app's own windows (the HUD's Stop).
   - **To confirm on a real recording:** clicks are recorded with Accessibility off. If they are, drop that permission from onboarding (1.2) and Settings (6.1) and update the canvas; onboarding then asks for two permissions.
6. **Processing** (5.1): runs after Stop, with a panel showing the steps.
   - **Key frames:** one every 10 s, plus one 300 ms after each click, plus scene changes. A scene change is a downscaled frame-difference above a threshold. Near-duplicates are removed. Frames are downscaled so the long side is at most 1280 and saved as JPEG at 0.8 quality.
   - **Transcription:** WhisperKit, run in the background. The default model is base.en; small and large-v3-turbo are offered for other languages. Models download to `~/Library/Application Support/Recorder/models/`.
   - **Package:** the package writer writes the files, then the atomic rename. The title is the first transcript phrase, cut to 60 characters, and can be renamed.
7. **Token estimator** (`Processing/TokenEstimator.swift`):
   - **Final estimate** (manifest, processing panel, Recordings window): the sum over the real frames of w×h/750, plus transcript characters ÷ 4. It includes click and scene frames, so it is usually higher than the last live projection; the UI shows the real number without comment.
   - **Live projection** (capture bar, HUD, menu): `(floor(t/10) + 1) × (w×h/750) + 200 × t/60`, with `t` in seconds and `w×h` the area's downscaled size (long side ≤ 1280). The `+ 1` is the frame at t=0. Click and scene frames are left out because they can't be predicted. Per minute, for the capture bar: `6 × w×h/750 + 200`.
   - Reference values (unit tests): 800×500 → 3.4k/min; 1280×800 → 8.4k/min; 760×560 at 1:12 → 4.8k; 1280×800 at 2:14 → 19.6k, at 6:40 → 57.3k, at 11:05 → 93.7k. The canvas shows 55.9k at 6:40 (HUD 4.1, 4.2 and menu 2.3); it is wrong and must be changed to 57.3k.
8. **Library** (5.2, 6.1–6.3):
   - **Recordings window:** list with date, length (coloured) and size; total disk use; AVKit playback with click markers on the timeline and a Clicks / Cursor toggle that draws the cursor from `cursor.json` over the video; transcript; package stats; copy `/recorder:last`; rename, delete, Show in Finder.
   - **Settings tabs:** General (permissions, length rule), Transcription (language, installed models), Storage (folder path).
9. **Dev signing:** dev builds use a stable Apple Development certificate, set in `project.yml`, so the Screen Recording permission survives rebuilds.

## MCP server + plugin (TypeScript, Bun)
- Use `@modelcontextprotocol/sdk` over stdio. The tools are read-only and work from the shared folder only:
  - `list_recordings()` → id, title, createdAt, duration, tokenEstimate, newest first
  - `get_recording({id?: string; last?: boolean})` returns:
    - the transcript with timestamps, the click list and the capture info as text;
    - the key frames as MCP `image` content blocks (base64 JPEG), each labelled with its timestamp and reason.
  - A guard limits how many frames are returned at once. Over the limit, it returns evenly spaced frames and says how many were left out (the cap is an assumption to tune during the eval).
- **Packaging:** `bun build --compile` for `darwin-arm64` and `darwin-x64`, joined with `lipo`, and copied into `Recorder.app/Contents/Resources/recorder-mcp` so the server version matches the app. The plugin's `.mcp.json` runs `/Applications/Recorder.app/Contents/Resources/recorder-mcp`. Shipping the binary inside the plugin repository was the alternative; it was rejected because compiled binaries don't belong in git.
- **Skills** (`plugin/skills/last`, `plugin/skills/list`) → `/recorder:last [lazy]` and `/recorder:list [lazy]`. The skill text tells the agent to:
  1. load the recording;
  2. restate the task;
  3. ask questions when something is unclear, unless `lazy` is given (then decide and list the assumptions in the final report);
  4. write a test that reproduces the bug first, then fix it;
  5. run the unit tests;
  6. stop and recommend a test setup if the project has none;
  7. end with a short report.

## Implementation order: two phases, the app first, then the MCP side
The package format is the only link between the two phases, so the app can be finished and checked on its own. The MCP phase then starts from real packages the app has written.

### Phase A: the macOS app (`app/`, `schema/`). Each milestone ends green in CI.
1. **A0 Scaffolding:**
   - MIT license and README;
   - the package-format JSON Schema and the golden fixture package;
   - XcodeGen project with a stable development signing certificate;
   - CI: `xcodebuild test` on macOS 15.
2. **A1 App shell:** menu bar, onboarding with real permission checks, Settings, Recordings store reading the fixture.
3. **A2 Capture:** area picker (all canvas states: default frame, one-axis resize, window mode, whole screen), SCStream recording, HUD, click tap, area lock.
4. **A3 Processing:** key frames, WhisperKit plus the model installer, package writer, processing panel.
5. **A4 Recordings window:** playback with markers, transcript, rename/delete, disk use.

**Phase A is done when:** a real recording produces a package that passes the schema check, plays back in the Recordings window, and its transcript, clicks and frames line up with what was shown. Several real packages are kept as test inputs for Phase B.

### Phase B: the MCP server and plugin (`mcp/`, `plugin/`)
1. **B0:** Bun project and `bun test` in CI; zod types matching the schema; tests on the golden fixture and on the real packages from Phase A.
2. **B1:** `list_recordings` and `get_recording` with frame capping; tested with the MCP Inspector.
3. **B2:** the plugin (`.mcp.json`, `/recorder:last`, `/recorder:list`, lazy mode, the agent instructions); local marketplace install; first true end-to-end run in Claude Code.
4. **B3:**
   - compile the MCP server into a universal binary and put it inside the .app;
   - Developer ID signing and notarization (release workflow, `notarytool`);
   - marketplace entry;
   - the 10-task eval recorded in `eval/results.md`, with the success threshold set after the first runs.

Later MVP work, not in the POC: the Chrome extension (DevTools console and network, written into the package as `console.json` and `network.json` under schema v1.x) and secret removal.

## Decisions
- License: **MIT**.
- Minimum system: **macOS 15**.
- Signing: a development certificate throughout. Developer ID signing and notarization are added in **B3**, at the end of the POC.
- Lazy mode stays a skill argument rather than an app setting.
- The minimum area size and the frame cap per `get_recording` are tuned during the eval.

## Verification
- **CI unit tests:**
  - Swift (`xcodebuild test`): package writer round-trip, schema validation of the output, token math against the reference values in item 7, area geometry (one-axis resize, clamping, conversion to area coordinates), click filtering outside the area.
  - TS (`bun test`): schema parsing of the fixture, `list`/`last` ordering, skipping `.partial` and non-ready packages, the error on a newer `schemaVersion`, frame capping.
- **MCP smoke test:** run `recorder-mcp` against a temporary folder holding the fixture, call the tools with `@modelcontextprotocol/inspector`, then inside Claude Code run `/plugin install` from the local marketplace and `/recorder:last` on the fixture.
- **Manual app check, on a Mac** (capture needs real permissions, so CI can't cover it):
  - onboarding grants;
  - default frame → resize width/height → Record;
  - the HUD at 5 and 10 min (debug flag to speed up the clock);
  - Stop → processing → ready → `/recorder:last` in Claude Code.
- **POC acceptance:** run the 10 eval tasks with each new build and record the pass/fail per task.
