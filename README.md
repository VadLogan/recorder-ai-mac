# Recorder AI

A free, open-source macOS menu bar app that records part of your screen, your voice and your clicks, and hands the recording to Claude Code as a package (timestamped transcript, key frames, clicks). Everything runs locally: no account, no cloud.

Recorder AI is an independent project, not affiliated with or endorsed by Anthropic.

Status: POC, Phase A0 (scaffolding). See [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md).

## Layout

- `app/`: the Swift macOS app (macOS 15+), generated with XcodeGen from `app/project.yml`
- `schema/`: the package format (`package-v1.schema.json`), a validator and the golden fixture package
- `mcp/`: the MCP server (TypeScript, Bun) that reads finished packages for a coding agent

The Claude Code plugin (the `/recorder:last` and `/recorder:list` skills, the plugin manifest and the marketplace) is kept in a separate repository, so it can also support other coding agents. This repository ships the MCP server the plugin starts.

## Build the app

```bash
brew install xcodegen
cd app && xcodegen && open Recorder.xcodeproj
```

Or from the terminal, rebuild and relaunch in one step (add `test` to run the unit tests first):

```bash
scripts/rebuild.sh
```

macOS ties Screen Recording, Microphone and the other permissions to the app's signature. Signed ad hoc, the app gets a new identity on every rebuild and loses them. Create a stable self-signed identity once per Mac (no password, no Apple account):

```bash
scripts/make-dev-cert.sh
```

`scripts/rebuild.sh` then signs with "Recorder Dev" in every worktree, and warns when it falls back to ad hoc. `scripts/check-signing.sh` builds twice and checks the identity stays the same. To sign with your Apple Development certificate instead, `cp app/Config/Local.xcconfig.example app/Config/Local.xcconfig` and set `DEVELOPMENT_TEAM`; it takes precedence.

Run the tests:

```bash
cd app && xcodegen && xcodebuild test -project Recorder.xcodeproj -scheme Recorder -destination 'platform=macOS'
```

## Test the MCP server

```bash
cd mcp && bun install && bun test
```

Run it against your recordings and call its tools from the MCP Inspector, or register it with Claude Code:

```bash
npx @modelcontextprotocol/inspector --cli bun mcp/src/server.ts --method tools/call --tool-name list_recordings
```

```bash
claude mcp add recorder -- bun $PWD/mcp/src/server.ts
```

Set `RECORDER_DIR` to read recordings from another folder.

## Check a package against the schema

```bash
pip install jsonschema
python3 schema/validate.py schema/fixtures/sample-recording
```

## License

MIT
