# POC and MVP Requirements: macOS Recorder for Claude Code

Dec 4, 2026 · @Vadym

## Product summary

A free, open-source macOS app records the developer's screen and voice, turns the recording into a package for the agent (transcript, key frames, clicks) and hands it to Claude Code over MCP, which implements the task shown. Everything runs locally: no account, no cloud and no project-side servers.

Positioning: not just "free", but fully open, fully local and with full agent context at the same time. According to reviews from October 2026, the closest competitors have only part of this:

| Product | Open source | Local | What the agent gets | Price |
| --- | --- | --- | --- | --- |
| Clipy | CLI and MCP only | no, cloud | transcript, frames, clicks, console, network | Pro $9/mo |
| ThinkRun | CLI and MCP only | yes | clicks, console, network, narration, screenshots | local mode free, Pro $19/mo |
| Cap | yes, mostly AGPL | local MCP, plus cloud | transcript, summary; no frames, clicks or console | CLI and MCP free, Pro $12/mo |
| This product | yes, all of it | yes | transcript, frames, clicks; console and network in MVP | free |

## Target user and main scenario

The first user is a developer recording a task for their own agent on their own Mac. Sharing recordings between people is out of scope.

1. The developer starts a recording in the app.
2. Shows on screen what is wrong and explains by voice what needs fixing.
3. Stops the recording. If needed, removes secrets with a separate post-recording function.
4. In Claude Code, calls the skill: `:last` takes the latest recording, `:list` shows all recordings to choose from.
5. The agent analyses the recording. When something is unclear it asks questions; in lazy mode it does not ask and acts on its own.
6. The agent implements the task and verifies it with unit tests.

## POC and MVP scope

The POC tests the core hypothesis: the agent can implement a task from a single recording with voice. The MVP adds a browser extension on top.

| Capability | POC | MVP |
| --- | --- | --- |
| Screen and microphone recording | yes | yes |
| Clicks and cursor position | yes | yes |
| Recording length indicator (yellow after 5 min, red after 10 min) | yes | yes |
| Approximate token counter for handing the recording to the agent | yes | yes |
| Local transcription | yes | yes |
| MCP server and skill (`:last`, `:list`) | yes | yes |
| Onboarding with permission requests | yes | yes |
| Viewing recordings in the app menu | yes | yes |
| Chrome extension: DevTools console and network | no | yes |
| Removing secrets after recording | not decided | not decided |

Out of scope:

- Windows and Linux: macOS only.
- Other agents, including Codex: Claude Code only.
- Keystroke recording: clicks and cursor only, so that passwords and tokens never end up in the package.
- LLM processing inside the app: understanding the recording is the agent's job.
- Sharing recordings between people, cloud storage.
- Internals of native apps (Figma desktop, Excel): for those, video and clicks only.

## Architecture

The Swift app records and processes; the TypeScript MCP server only reads finished packages from a shared folder; there is no other channel between them.

&#91;embedded content: architecture · 4 components in the POC, extension in the MVP\]

The dashed box is the extension, which arrives only in the MVP.

- **Swift** handles recording (ScreenCaptureKit, permissions, system audio), local transcription, frame extraction and the UI.
- **TypeScript** is chosen for the MCP server: TS has the most mature MCP SDK, it is the author's main language, and the MCP part can be updated without rebuilding, re-signing and re-notarizing the app. The server is compiled into a single binary (`bun build --compile`) and shipped inside the .app, so users do not need Node.
- **The contract** between the parts is the package format in `~/Library/Application Support/<app>/recordings/<id>/` with a `schemaVersion` field, so a new app version does not break an older MCP server.
- **Claude Code** launches the MCP server itself as a separate process over stdio; the server and the skill ship as one plugin.

## Functional requirements

The app only records and deterministically extracts data; all understanding and implementation of the task stays with Claude Code.

### Recording

- Screen and microphone recording.
- Clicks and cursor position are recorded; keystrokes are not.
- Length indicator: no warning up to 5 minutes, yellow after 5 minutes, red after 10 minutes.
- Approximate counter of tokens needed to hand the recording to the agent (frames plus transcript). For Claude an image costs roughly width × height / 750 tokens. UI label: "cost of handing over the recording", not "cost of the task", because the tokens spent on the implementation itself cannot be estimated upfront.

### Transcription

- Local models only. The app offers to install a model and describes which languages each one handles best.
- Default language is English. The user can pick another model and explain in their native language.

### Package for the agent

- Timestamped transcript, key frames, click events.
- The package format is versioned (`schemaVersion`), because the Swift app writes it and a separate MCP server reads it.

### Secrets on screen

- Removing secrets is a separate function the user runs after recording and before the package goes to the agent.

### Skill and agent behaviour

- `:last` — latest recording, `:list` — list of all recordings to choose from.
- By default the agent asks questions when something in the recording is unclear.
- Lazy mode: the agent does not ask, it takes the task and does it.

### Verifying the result

- In the POC the agent verifies its work with unit tests.
- If the project has no tests, the agent stops and writes a recommendation on how to set tests up.

## Installation, permissions, storage

The user installs two things: the signed app via a download link and a Claude Code plugin that contains the MCP server and the skill.

- **App** is downloaded via a link, signed and notarized. This requires the Apple Developer Program, about $99 a year. Without a signature, macOS Sequoia only launches the app via System Settings → "Open Anyway".
- **MCP server and skill** are packaged as one Claude Code plugin and installed with a single `/plugin install` command.
- **Permissions.** After installation an onboarding screen requests Screen Recording, Microphone and Accessibility (for clicks) and shows the status of each.
- **Storage.** Recordings are kept until the user deletes them. The app menu lists recordings, plays the video and shows how much disk space they take.
- **Development.** Dev builds are signed with a stable Apple Development certificate; otherwise the Screen Recording permission may reset after every rebuild.

## POC success criteria

The POC is run on a fixed set of 10 real tasks from the author's own projects; the success threshold is set during the trial runs.

- The end-to-end scenario works: record → stop → skill in Claude Code → task done.
- Every new POC version is tested on the same 10 tasks so results stay comparable.

* [ ] Pick 10 test tasks of different types (e.g. a layout bug, a broken form, a wrong error message)
* [ ] Set the success threshold after the first runs

## Open decisions

The main open decision is the license; the remaining items can be settled during the POC.

### License: MIT or AGPL

|  | MIT | AGPL-3.0 |
| --- | --- | --- |
| Use and modify | anyone may | anyone may |
| Embed in a closed paid product | allowed, keeping the copyright notice is enough | not allowed: a modified version, including one run as a network service, must be published under AGPL |
| Company attitude | adopt freely | often avoid |
| Example in this niche | Clipy and ThinkRun MCP and CLI | Cap |

MIT maximises adoption and contributors, but any company can turn the project into a closed paid product. AGPL prevents that at the cost of fewer adoptions. Recommendation for a community project: MIT if the goal is reach; AGPL if it matters that forks stay open. This is not legal advice.

### Other open questions

- Whether secret removal is part of the POC or only the MVP, and how it works: manual frame removal or automatic blurring.
- From which stage the app is signed and notarized: already in the POC or only in the MVP.
- Whether the agent in lazy mode lists the assumptions it made instead of asking (proposal: yes, in the final report).
- Whether the agent first writes a test reproducing the shown bug and only then fixes it (proposal: yes; a unit test alone often misses visual bugs).
- How recordings are named in `:list` (proposal: from the first phrase of the transcript, renamable).

## Sources

- [Codersera: Best Screen Recorders for AI Coding Agents](https://codersera.com/vetted/best-screen-recorder-for-ai-coding-agents) — competitor prices and capabilities, October 2026. The publisher promotes Clipy.
