// MCP server over stdio: read-only tools that hand finished recordings to a coding agent.
// Tool names and arguments are the interface the separate skills repository relies on.
import { unlinkSync } from "node:fs";
import { appendFile, mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { type Recording, RecordingError, damaged, lastRecording, listRecordings, loadRecording, recordingsDir } from "./package";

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

const oneLine = (s: string) => s.replace(/\s*[\r\n]+\s*/g, " ").trim();

/** Whole seconds as m:ss, for the header. */
const clock = (s: number) => {
  const t = Math.round(s);
  return `${Math.floor(t / 60)}:${String(t % 60).padStart(2, "0")}`;
};

/** Two plain-text lines that open get_recording: no markdown heading, so Claude Code's preview stays compact (020). */
export function header(r: Recording, shown: number): string {
  const m = r.manifest;
  const total = r.frames.length;
  const frames = shown < total ? `${shown} of ${total} frames` : `${total} frames`;
  const clicks = r.clicks.length ? `${r.clicks.length} clicks` : "no clicks";
  const voice = r.transcript.length ? `voice in ${m.transcription.language}` : "no voice";
  return [`🤖 Recorder · “${oneLine(m.title)}”`, [clock(m.durationSec), frames, clicks, voice].join(" · ")].join("\n");
}

function describe(r: Recording, shown: number): string {
  const m = r.manifest;
  const { rect, frameSize, mode } = m.capture;
  const scale = (frameSize.width / rect.width).toFixed(3);
  return [
    header(r, shown),
    `id ${m.id}, recorded ${m.createdAt}`,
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

const now = () => new Date().toISOString().replace(/\.\d+Z$/, "Z");

/** Status side channel the app watches: `<pid>.json` (who is connected, what it reads) and `reads.jsonl`. */
export const agentDir = (root: string) => join(dirname(root), "agent");

export type AgentStatus = ReturnType<typeof agentStatus>;

/** Bookkeeping only: every failure is logged to stderr and swallowed so tools never fail because of it. */
export function agentStatus(dir: string, pid = process.pid) {
  const file = join(dir, `${pid}.json`);
  let state = { pid, client: null as string | null, startedAt: now(), reading: null as string | null };
  let queue = Promise.resolve();
  const safe = (what: string, f: () => Promise<void>) =>
    (queue = queue.then(f).catch((e) => console.error(`recorder: agent status ${what} failed: ${e}`)));
  return {
    file,
    /** Atomic rewrite (temp + rename), serialised so writes land in order. */
    write: (patch: Partial<typeof state>) => {
      state = { ...state, ...patch };
      const json = JSON.stringify(state);
      return safe("write", async () => {
        await mkdir(dir, { recursive: true });
        await writeFile(`${file}.tmp`, json);
        await rename(`${file}.tmp`, file);
      });
    },
    read: (id: string, frames: number) =>
      safe("append", async () => {
        await mkdir(dir, { recursive: true });
        await appendFile(join(dir, "reads.jsonl"), JSON.stringify({ id, at: now(), frames }) + "\n");
      }),
    remove: () => {
      try {
        unlinkSync(file);
      } catch {}
    },
  };
}

export function createServer(root = recordingsDir(), status: AgentStatus = agentStatus(agentDir(root))): McpServer {
  const server = new McpServer({ name: "recorder", version: "0.1.0" });
  server.server.oninitialized = () => void status.write({ client: server.server.getClientVersion()?.name ?? null });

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
      try {
        return await getRecording(id);
      } catch (e) {
        const [reason, todo] =
          e instanceof RecordingError ? [e.reason, e.todo] : ["unexpected error", String((e as Error)?.message ?? e)];
        const text = `🤖 Recorder · couldn't load the recording: ${oneLine(reason)}\n${oneLine(todo)}`;
        return { content: [{ type: "text" as const, text }], isError: true };
      }
    },
  );

  async function getRecording(id: string | undefined) {
    const r = id ? await loadRecording(id, root) : await lastRecording(root);
    if (!r) throw new RecordingError("no recordings yet", "Record one with Recorder.");
    const frames = pickEvenly(r.frames, MAX_FRAMES);
    await status.write({ reading: r.manifest.id });
    let images: Buffer[];
    try {
      images = await Promise.all(frames.map((f) => readFile(join(r.dir, f.file)).catch(() => Promise.reject(damaged(f.file)))));
      await status.read(r.manifest.id, frames.length); // before clearing reading, so the app sees both at once
    } finally {
      await status.write({ reading: null });
    }
    return {
      content: [
        { type: "text" as const, text: describe(r, frames.length) },
        ...frames.flatMap((f, i) => [
          { type: "text" as const, text: `Frame ${f.file.slice(7, 11)} at ${time(f.t)} (${f.reason})` },
          { type: "image" as const, data: images[i]!.toString("base64"), mimeType: "image/jpeg" },
        ]),
      ],
    };
  }

  return server;
}

if (import.meta.main) {
  const root = recordingsDir();
  const status = agentStatus(agentDir(root));
  process.on("exit", status.remove);
  for (const sig of ["SIGINT", "SIGTERM"]) process.on(sig, () => process.exit(0));
  process.stdin.on("end", () => process.exit(0));
  await createServer(root, status).connect(new StdioServerTransport());
}
