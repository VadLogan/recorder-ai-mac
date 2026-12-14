// MCP server over stdio: tools that hand finished recordings to a coding agent.
// All read-only except mark_recording_done, which writes only a recording's progress.json.
// Tool names and arguments are the interface the separate skills repository relies on.
import { unlinkSync } from "node:fs";
import { appendFile, mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import {
  type Mark,
  type Recording,
  checkMarks,
  lastRecording,
  listRecordings,
  loadRecording,
  markRecordingDone,
  RecordingError,
  damaged,
  recordingsDir,
} from "./package";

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
export function header(r: Pick<Recording, "manifest" | "transcript" | "clicks" | "frames" | "marks" | "progress">, shown: number): string {
  const m = r.manifest;
  const total = r.frames.length;
  const frames = shown < total ? `${shown} of ${total} frames` : `${total} frames`;
  const clicks = r.clicks.length ? `${r.clicks.length} clicks` : "no clicks";
  const voice = r.transcript.length ? `voice in ${m.transcription.language}` : "no voice";
  const marks = r.marks.length ? [marksDone(r)] : [];
  return [`🤖 Recorder · “${oneLine(m.title)}”`, [clock(m.durationSec), frames, clicks, voice, ...marks].join(" · ")].join("\n");
}

/** `<done> of <N> marks done`, for the header and list_recordings. */
export const marksDone = (r: Pick<Recording, "marks" | "progress">) =>
  `${r.marks.filter((m) => r.progress.marks[m.n]?.done).length} of ${r.marks.length} marks done`;

/** The tool's error: exactly two lines (020, B-026). `action` is what failed, e.g. "load the recording". */
function failure(action: string, e: unknown) {
  const [reason, todo] =
    e instanceof RecordingError ? [e.reason, e.todo] : ["unexpected error", String((e as Error)?.message ?? e)];
  const text = `🤖 Recorder · couldn't ${action}: ${oneLine(reason)}\n${oneLine(todo)}`;
  return { content: [{ type: "text" as const, text }], isError: true };
}

const quote = (s: string) => `“${s.trim()}”`;

function where(m: Mark): string {
  const el = m.element ? ` on ${m.element.role}${m.element.label ? ` ${quote(m.element.label)}` : ""}` : "";
  if (m.type === "drawing" && m.bounds) {
    const { x, y, width, height } = m.bounds;
    return `around (${x}, ${y}) → (${x + width}, ${y + height})${el}`;
  }
  return `at (${m.point?.x}, ${m.point?.y})${el}`;
}

function describeMarks(r: Recording, shown: Mark[]): string[] {
  if (!r.marks.length) return [];
  const all = r.marks.length;
  return [
    "",
    "## Marks",
    `Each mark is a task: a place the user pointed at (click) or drew around (drawing), and the words for it. Coordinates as for clicks; each mark's still follows the key frames.`,
    shown.length < all ? `Showing mark${shown.length === 1 ? "" : "s"} ${shown.map((k) => k.n).join(", ")} of ${all}.` : `All ${all} marks follow.`,
    ...shown.flatMap((k) => {
      const p = r.progress.marks[k.n];
      const state = !p?.done ? "to do" : p.by === "claude" ? `done by claude, ${p.at}` : "done by user";
      return [
        "",
        `Mark ${k.n} (${k.type}) at ${time(k.t)}: ${state}`,
        `Where: ${where(k)}`,
        `Fix: ${k.fix.trim() || "(nothing said or typed)"}`,
        ...(k.said.trim() ? [`Said: ${quote(k.said)}`] : []),
        ...(k.typed?.trim() ? [`Typed: ${quote(k.typed)}`] : []),
      ];
    }),
  ];
}

function describe(r: Recording, shown: number, marks: Mark[]): string {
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
    ...describeMarks(r, marks),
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
      const lines = await Promise.all(
        list.map(async (m) => {
          const line = `${m.id}  ${m.createdAt}  ${time(m.durationSec)}  ~${m.tokenEstimate} tokens  ${m.title}`;
          if (!m.counts.marks) return line;
          const r = await loadRecording(m.id, root).catch(() => undefined); // a damaged one still lists, without progress
          return r?.marks.length ? `${line} · ${marksDone(r)}` : line;
        }),
      );
      const text = lines.length ? lines.join("\n") : "No recordings yet. Record one with Recorder.";
      return { content: [{ type: "text", text }] };
    },
  );

  server.registerTool(
    "get_recording",
    {
      title: "Get recording",
      description:
        "Loads one recording for the task it shows: transcript with timestamps, clicks, capture info and key frames as images. When the user marked places while recording, also each mark (where, the fix wanted, the words, done or not) with a still. Omit id for the latest recording; omit marks for all of them.",
      inputSchema: {
        id: z.string().optional().describe("Recording id from list_recordings. Omit for the latest."),
        marks: z.array(z.number().int().min(1)).optional().describe("Mark numbers to load, e.g. [2, 3]. Omit for all."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ id, marks }) => {
      try {
        return await getRecording(id, marks);
      } catch (e) {
        return failure("load the recording", e);
      }
    },
  );

  async function getRecording(id: string | undefined, chosen: number[] | undefined) {
    const r = id ? await loadRecording(id, root) : await lastRecording(root);
    if (!r) throw new RecordingError("no recordings yet", "Record one with Recorder.");
    if (chosen?.length) checkMarks(r, chosen);
    const marks = chosen?.length ? r.marks.filter((m) => chosen.includes(m.n)) : r.marks;
    const frames = pickEvenly(r.frames, MAX_FRAMES);
    const read = (file: string) => readFile(join(r.dir, file)).catch(() => Promise.reject(damaged(file)));
    await status.write({ reading: r.manifest.id });
    let images: Buffer[];
    let stills: Buffer[];
    try {
      [images, stills] = await Promise.all([Promise.all(frames.map((f) => read(f.file))), Promise.all(marks.map((m) => read(m.still)))]);
      await status.read(r.manifest.id, frames.length); // before clearing reading, so the app sees both at once
    } finally {
      await status.write({ reading: null });
    }
    return {
      content: [
        { type: "text" as const, text: describe(r, frames.length, marks) },
        ...frames.flatMap((f, i) => [
          { type: "text" as const, text: `Frame ${f.file.slice(7, 11)} at ${time(f.t)} (${f.reason})` },
          { type: "image" as const, data: images[i]!.toString("base64"), mimeType: "image/jpeg" },
        ]),
        ...marks.flatMap((m, i) => [
          { type: "text" as const, text: `Still for mark ${m.n}` },
          { type: "image" as const, data: stills[i]!.toString("base64"), mimeType: "image/jpeg" },
        ]),
      ],
    };
  }

  server.registerTool(
    "mark_recording_done",
    {
      title: "Mark recording marks done",
      description:
        "Records that marks of a recording are done (or not done again), so the user sees progress in Recorder. Writes only the recording's progress.json.",
      inputSchema: {
        id: z.string().describe("Recording id from list_recordings or get_recording."),
        marks: z.array(z.number().int().min(1)).min(1).describe("Mark numbers, e.g. [1, 2]."),
        done: z.boolean().default(true).describe("false marks them not done again."),
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    async ({ id, marks, done }) => {
      try {
        const r = await markRecordingDone(id, marks, done, root);
        const list = marks.join(", ");
        const text = `Recording ${id}: mark${marks.length === 1 ? "" : "s"} ${list} ${done ? "done" : "not done"}. ${marksDone(r)}.`;
        return { content: [{ type: "text", text }] };
      } catch (e) {
        return failure("mark the recording", e);
      }
    },
  );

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
