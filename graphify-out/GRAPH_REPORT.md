# Graph Report - recorder-ai  (2026-12-05)

## Corpus Check
- Corpus is ~19,459 words - fits in a single context window. You may not need a graph.

## Summary
- 714 nodes · 1317 edges · 46 communities
- Extraction: 90% EXTRACTED · 10% INFERRED · 0% AMBIGUOUS · INFERRED: 132 edges (avg confidence: 0.85)
- Token cost: 153,543 input · 0 output

## Community Hubs (Navigation)
- Area Geometry Math
- Input Recorder
- Area Picker UI
- Recording Session
- Resize Handles
- Transcription Models
- Capture Controller & HotKey
- Sample Manifest Fixture
- Schema Array Defs
- Recordings Library
- Permissions
- Token Estimator
- CI, Licensing & Schema
- Key Frame Extraction
- Recordings Window
- MCP Server & Plugin Plan
- Product Requirements
- Length Level Indicator
- Onboarding Flow
- Library Tests
- HUD & Click Buttons
- Schema Capture Defs
- App Entry & Menu
- Schema Manifest Status
- Schema Transcription
- Build Targets & WhisperKit
- Schema Transcript Segment
- Schema Frame Size
- Processing View
- Sample Key Frames
- Schema Click Event
- Schema Cursor Sample
- Schema Frame Entry
- Capture Module Imports
- Playback Player
- Schema Validator Script
- Settings View
- Schema Defs Root
- Input Privacy Decisions
- Processing Requirements
- Roadmap & Eval
- Schema Rect
- Schema ID Field
- Schema Title Field
- Schema Token Estimate
- Schema Version

## God Nodes (most connected - your core abstractions)
1. `Library` - 30 edges
2. `Implementation plan (POC)` - 28 edges
3. `XCTAssertEqual()` - 27 edges
4. `RecordingSession` - 26 edges
5. `Button` - 24 edges
6. `POC and MVP Requirements` - 22 edges
7. `CaptureController` - 21 edges
8. `Manifest` - 21 edges
9. `RecordingDetail` - 20 edges
10. `ModelInstaller` - 20 edges

## Surprising Connections (you probably didn't know these)
- `Menu bar (MenuBarExtra)` --references--> `RecorderApp`  [INFERRED]
  docs/IMPLEMENTATION_PLAN.md → app/Sources/App/RecorderApp.swift
- `Area picker overlay` --references--> `AreaPicker`  [INFERRED]
  docs/IMPLEMENTATION_PLAN.md → app/Sources/Capture/AreaPicker.swift
- `SCStream recording + HUD` --references--> `RecordingSession`  [INFERRED]
  docs/IMPLEMENTATION_PLAN.md → app/Sources/Capture/RecordingSession.swift
- `Input recorder (NSEvent global monitor)` --references--> `InputRecorder`  [INFERRED]
  docs/IMPLEMENTATION_PLAN.md → app/Sources/Input/InputRecorder.swift
- `Library: Recordings window + Settings` --references--> `Library`  [INFERRED]
  docs/IMPLEMENTATION_PLAN.md → app/Sources/Library/Library.swift

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **Record -> package -> MCP -> skill end-to-end flow** — docs_implementation_plan_recording_scstream, docs_implementation_plan_package_writer, docs_implementation_plan_package_format_v1, docs_implementation_plan_mcp_server, docs_implementation_plan_recorder_last_skill [INFERRED 0.85]
- **Processing pipeline after Stop** — docs_implementation_plan_key_frames, docs_implementation_plan_whisperkit_transcription, docs_implementation_plan_package_writer, docs_implementation_plan_token_estimator [EXTRACTED 1.00]
- **Sample Recording Key-Frame Sequence (0.0s to 20.0s)** — schema_fixtures_sample_recording_frames_0001, schema_fixtures_sample_recording_frames_0002, schema_fixtures_sample_recording_frames_0003, schema_fixtures_sample_recording_frames_0004 [INFERRED 0.95]

## Communities (46 total, 0 thin omitted)

### Community 0 - "Area Geometry Math"
Cohesion: 0.06
Nodes (31): AreaGeometry, CGFloat, CGPoint, CGRect, CGSize, .moveThumb, newerSchema, readJSON() (+23 more)

### Community 1 - "Input Recorder"
Cohesion: 0.11
Nodes (40): InputRecorder, .now, Any, CGPoint, CGRect, Date, Double, Timer (+32 more)

### Community 2 - "Area Picker UI"
Cohesion: 0.09
Nodes (29): AreaPicker, CaptureTarget, KeyPanel, .canBecomeKey, NSScreen, .displayID, PickerModel, .mode (+21 more)

### Community 3 - "Recording Session"
Cohesion: 0.07
Nodes (29): CaptureError, .errorDescription, notFound, RecordingSession, .level, StreamSink, .level, CGRect (+21 more)

### Community 4 - "Resize Handles"
Cohesion: 0.07
Nodes (30): Handle, bottom, bottomLeft, bottomRight, left, .movesBottom, .movesLeft, .movesRight (+22 more)

### Community 5 - "Transcription Models"
Cohesion: 0.14
Nodes (17): ModelPicker, .body, .body, ModelCatalog, Prefs, Bool, String, TranscriptionModel (+9 more)

### Community 6 - "Capture Controller & HotKey"
Cohesion: 0.10
Nodes (17): HotKey, Void, .body, CaptureController, .isIdle, .session, State, idle (+9 more)

### Community 7 - "Sample Manifest Fixture"
Cohesion: 0.08
Nodes (25): capture, displayScale, frameSize, mode, rect, counts, clicks, frames (+17 more)

### Community 8 - "Schema Array Defs"
Cohesion: 0.11
Nodes (22): items, minimum, type, properties, items, type, items, minimum (+14 more)

### Community 9 - "Recordings Library"
Cohesion: 0.20
Nodes (13): Library, .defaultRoot, .ready, .totalBytes, Recording, .id, String, URL (+5 more)

### Community 10 - "Permissions"
Cohesion: 0.15
Nodes (17): .permissionsMenu, PermissionRows, .body, Kind, accessibility, .id, microphone, .reason (+9 more)

### Community 11 - "Token Estimator"
Cohesion: 0.15
Nodes (10): .captureBar, .tokens, CGFloat, CGSize, Date, Double, String, TokenEstimator (+2 more)

### Community 12 - "CI, Licensing & Schema"
Cohesion: 0.12
Nodes (15): CI workflow, CI schema job (validate.py on fixture), Stable dev signing certificate, License decision: MIT vs AGPL, Golden fixture package (sample-recording), Local.xcconfig signing team, MIT License, Recorder for Claude Code (+7 more)

### Community 13 - "Key Frame Extraction"
Cohesion: 0.23
Nodes (9): Candidate, KeyFrames, Output, Double, URL, CGImage, ImageIO, UInt8 (+1 more)

### Community 14 - "Recordings Window"
Cohesion: 0.18
Nodes (13): RecordingDetail, .handOff, .m, .packageCard, RecordingRow, .body, RecordingsView, .body (+5 more)

### Community 15 - "MCP Server & Plugin Plan"
Cohesion: 0.26
Nodes (14): Claude Code plugin (recorder), Design canvas artifact, Frame cap guard, get_recording tool, Implementation plan (POC), Lazy mode, list_recordings tool, Recorder MCP server (TypeScript, Bun) (+6 more)

### Community 16 - "Product Requirements"
Cohesion: 0.20
Nodes (14): Cap, Chrome extension (DevTools console/network, MVP), Clipy, Codersera: Best Screen Recorders for AI Coding Agents, Lazy mode, Record -> stop -> skill -> task done scenario, Versioned package contract (schemaVersion), Fully open, fully local recorder for Claude Code (+6 more)

### Community 17 - "Length Level Indicator"
Cohesion: 0.15
Nodes (11): .color, Color, LengthLevel, ok, over, warn, .warning, Double (+3 more)

### Community 18 - "Onboarding Flow"
Cohesion: 0.32
Nodes (12): ModelStep, OnboardingView, .body, PermissionsStep, PluginStep, Point, .body, String (+4 more)

### Community 19 - "Library Tests"
Cohesion: 0.18
Nodes (6): LibraryTests, NSView, Any, String, T, URL

### Community 20 - "HUD & Click Buttons"
Cohesion: 0.18
Nodes (11): HUDView, .body, Void, formatDuration(), .transcript, .body, .body, Button (+3 more)

### Community 21 - "Schema Capture Defs"
Cohesion: 0.17
Nodes (12): properties, required, type, exclusiveMinimum, type, description, $ref, enum (+4 more)

### Community 22 - "App Entry & Menu"
Cohesion: 0.22
Nodes (9): App, MenuContent, .idle, RecorderApp, .body, Bool, String, Scene (+1 more)

### Community 23 - "Schema Manifest Status"
Cohesion: 0.18
Nodes (11): required, type, format, type, $ref, properties, counts, createdAt (+3 more)

### Community 24 - "Schema Transcription"
Cohesion: 0.18
Nodes (11): description, minLength, type, minLength, type, language, model, transcription (+3 more)

### Community 25 - "Build Targets & WhisperKit"
Cohesion: 0.22
Nodes (10): CI app job (xcodebuild test on macos-15), audio-input entitlement, LSUIElement (no Dock icon), Recorder app target, RecorderTests target, WhisperKit 1.1.1 package, Menu bar (MenuBarExtra), WhisperKit transcription (+2 more)

### Community 26 - "Schema Transcript Segment"
Cohesion: 0.20
Nodes (10): segment, $ref, end, start, text, properties, required, type (+2 more)

### Community 27 - "Schema Frame Size"
Cohesion: 0.20
Nodes (10): size, minimum, type, height, width, properties, required, type (+2 more)

### Community 28 - "Processing View"
Cohesion: 0.33
Nodes (6): ProcessingJob, ProcessingView, .body, Bool, String, URL

### Community 29 - "Sample Key Frames"
Cohesion: 0.36
Nodes (9): Key Frame 0001 (t=0.0s, interval), Synthetic 'Create your account' Form Screen, Dark Primary Button Bar (unlabeled), Burned-in Timestamp Overlay (t = N s), Key Frame 0002 (t=9.2s, click), 'Create account clicked' State, Key Frame 0003 (t=12.7s, click), Heading Renders 'undefined' (fixture generator bug?) (+1 more)

### Community 30 - "Schema Click Event"
Cohesion: 0.22
Nodes (9): enum, properties, required, type, click, button, x, minimum (+1 more)

### Community 31 - "Schema Cursor Sample"
Cohesion: 0.22
Nodes (9): properties, required, type, cursorSample, t, y, $ref, minimum (+1 more)

### Community 32 - "Schema Frame Entry"
Cohesion: 0.22
Nodes (9): frame, pattern, type, properties, required, type, file, reason (+1 more)

### Community 33 - "Capture Module Imports"
Cohesion: 0.25
Nodes (5): AreaLockView, .body, CGRect, AppKit, ApplicationServices

### Community 34 - "Playback Player"
Cohesion: 0.29
Nodes (5): PlayerModel, .timeline, Any, Double, URL

### Community 35 - "Schema Validator Script"
Cohesion: 0.25
Nodes (7): json, jsonschema, Path, pathlib, check(), Check a recording package folder against package-v1.schema.json. Usage: python3…, sys

### Community 36 - "Settings View"
Cohesion: 0.38
Nodes (6): General, .body, SettingsView, .body, Storage, .body

### Community 37 - "Schema Defs Root"
Cohesion: 0.29
Nodes (7): $defs, manifest, seconds, required, type, minimum, type

### Community 38 - "Input Privacy Decisions"
Cohesion: 0.40
Nodes (5): Drop Accessibility permission?, Input recorder (NSEvent global monitor), Onboarding with permission checks, No keystroke recording, Screen Recording, Microphone, Accessibility permissions

### Community 39 - "Processing Requirements"
Cohesion: 0.40
Nodes (5): Key frames extraction, SCStream recording + HUD, Token estimator, Recording length indicator (5/10 min), Token counter (w*h/750 per image)

### Community 40 - "Roadmap & Eval"
Cohesion: 0.40
Nodes (5): Phase A: macOS app (A0-A4), Phase B: MCP server and plugin (B0-B3), 10-task POC eval, Signing and notarization (Apple Developer Program), POC success criteria (10 real tasks)

### Community 41 - "Schema Rect"
Cohesion: 0.40
Nodes (5): rect, description, properties, required, type

### Community 42 - "Schema ID Field"
Cohesion: 0.50
Nodes (4): description, pattern, type, id

### Community 43 - "Schema Title Field"
Cohesion: 0.50
Nodes (4): title, description, minLength, type

### Community 44 - "Schema Token Estimate"
Cohesion: 0.50
Nodes (4): tokenEstimate, description, minimum, type

### Community 45 - "Schema Version"
Cohesion: 0.67
Nodes (3): schemaVersion, const, description

## Ambiguous Edges - Review These
- `'Create account clicked' State` → `Heading Renders 'undefined' (fixture generator bug?)`  [AMBIGUOUS]
  schema/fixtures/sample-recording/frames/0003.jpg · relation: conceptually_related_to

## Knowledge Gaps
- **171 isolated node(s):** `Carbon.HIToolbox`, `top`, `bottom`, `left`, `right` (+166 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 256 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **What is the exact relationship between `'Create account clicked' State` and `Heading Renders 'undefined' (fixture generator bug?)`?**
  _Edge tagged AMBIGUOUS (relation: conceptually_related_to) - confidence is low._
- **Why does `Package format v1 (schemaVersion 1)` connect `MCP Server & Plugin Plan` to `Product Requirements`, `Input Recorder`, `CI, Licensing & Schema`?**
  _High betweenness centrality (0.311) - this node is a cross-community bridge._
- **Why does `Manifest` connect `Input Recorder` to `Area Geometry Math`, `Area Picker UI`, `Recording Session`, `Recordings Library`, `Recordings Window`, `MCP Server & Plugin Plan`, `Processing View`?**
  _High betweenness centrality (0.259) - this node is a cross-community bridge._
- **Why does `$defs` connect `Schema Defs Root` to `Schema Frame Entry`, `CI, Licensing & Schema`, `Schema Transcript Segment`, `Schema Frame Size`, `Schema Click Event`, `Schema Cursor Sample`?**
  _High betweenness centrality (0.243) - this node is a cross-community bridge._
- **Are the 6 inferred relationships involving `Library` (e.g. with `.idle` and `.body`) actually correct?**
  _`Library` has 6 INFERRED edges - model-reasoned connections that need verification._
- **Are the 16 inferred relationships involving `XCTAssertEqual()` (e.g. with `.testClickPointsAreAreaRelativeAndOutsideIsDropped()` and `.testDefaultFrameIsCentred800x500()`) actually correct?**
  _`XCTAssertEqual()` has 16 INFERRED edges - model-reasoned connections that need verification._
- **Are the 17 inferred relationships involving `Button` (e.g. with `.body` and `.idle`) actually correct?**
  _`Button` has 17 INFERRED edges - model-reasoned connections that need verification._