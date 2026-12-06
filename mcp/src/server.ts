// MCP server over stdio: read-only tools that hand finished recordings to a coding agent.
// Tool names and arguments are the interface the separate skills repository relies on.
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { type Recording, lastRecording, listRecordings, loadRecording, recordingsDir } from "./package";

// ponytail: fixed cap, tune during the eval (plan, Decisions); add a tool argument if agents need more.
export const MAX_FRAMES = 20;

/** Up to `n` items spread evenly from first to last. */
export function pickEvenly<T>(items: T[], n: number): T[] {
  if (items.length <= n) return items;
  if (n <= 1) return items.slice(0, n);
  return Array.from({ length: n }, (_, i) => items[Math.round((i * (items.length - 1)) / (n - 1))]!);
}

const time = (s: number) => {
  const m = Math.floor(s / 60);
  return `${String(m).padStart(2, "0")}:${(s - m * 60).toFixed(1).padStart(4, "0")}`;
};

function describe(r: Recording, shown: number): string {
  const m = r.manifest;
  const { rect, frameSize, mode } = m.capture;
  const scale = (frameSize.width / rect.width).toFixed(3);
  return [
    `# ${m.title}`,
    `id ${m.id}, recorded ${m.createdAt}, ${time(m.durationSec)} long, ~${m.tokenEstimate} tokens`,
    `Capture: ${mode}, ${rect.width}×${rect.height} pt; frames are ${frameSize.width}×${frameSize.height} px (${scale} px per pt).`,
    `Times are seconds from the start. Click coordinates are points from the top-left of the capture area; multiply by ${scale} to place them on a frame.`,
    "",
    `## Transcript (${m.transcription.model}, ${m.transcription.language})`,
    ...(r.transcript.length ? r.transcript.map((s) => `[${time(s.start)}–${time(s.end)}] ${s.text.trim()}`) : ["(no speech)"]),
    "",
    "## Clicks",
    ...(r.clicks.length ? r.clicks.map((c) => `[${time(c.t)}] ${c.button} at (${c.x}, ${c.y})`) : ["(none)"]),
    "",
    "## Key frames",
    shown < r.frames.length
      ? `Showing ${shown} of ${r.frames.length} frames, evenly spaced; ${r.frames.length - shown} left out.`
      : `All ${r.frames.length} frames follow.`,
  ].join("\n");
}

export function createServer(root = recordingsDir()): McpServer {
  const server = new McpServer({ name: "recorder", version: "0.1.0" });

  server.registerTool(
    "list_recordings",
    {
      title: "List recordings",
      description: "Lists finished screen recordings (screen, voice and clicks) made with Recorder, newest first.",
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async () => {
      const list = await listRecordings(root);
      const text = list.length
        ? list
            .map((m) => `${m.id}  ${m.createdAt}  ${time(m.durationSec)}  ~${m.tokenEstimate} tokens  ${m.title}`)
            .join("\n")
        : "No recordings yet. Record one with Recorder.";
      return { content: [{ type: "text", text }] };
    },
  );

  server.registerTool(
    "get_recording",
    {
      title: "Get recording",
      description:
        "Loads one recording for the task it shows: transcript with timestamps, clicks, capture info and key frames as images. Omit id for the latest recording.",
      inputSchema: { id: z.string().optional().describe("Recording id from list_recordings. Omit for the latest.") },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ id }) => {
      const r = id ? await loadRecording(id, root) : await lastRecording(root);
      if (!r) return { content: [{ type: "text", text: "No recordings yet. Record one with Recorder." }], isError: true };
      const frames = pickEvenly(r.frames, MAX_FRAMES);
      const images = await Promise.all(frames.map((f) => readFile(join(r.dir, f.file))));
      return {
        content: [
          { type: "text", text: describe(r, frames.length) },
          ...frames.flatMap((f, i) => [
            { type: "text" as const, text: `Frame ${f.file.slice(7, 11)} at ${time(f.t)} (${f.reason})` },
            { type: "image" as const, data: images[i]!.toString("base64"), mimeType: "image/jpeg" },
          ]),
        ],
      };
    },
  );

  return server;
}

if (import.meta.main) await createServer().connect(new StdioServerTransport());
