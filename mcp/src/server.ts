// MCP server over stdio: tools that hand finished recordings and guides to a coding agent.
// All read-only except mark_guide_done, which writes only a guide's progress.json.
// Tool names and arguments are the interface the separate skills repository relies on.
import { unlinkSync } from "node:fs";
import { appendFile, mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import {
  type Guide,
  type Mark,
  type Recording,
  checkMarks,
  fixOf,
  lastGuide,
  lastRecording,
  listGuides,
  listRecordings,
  loadGuide,
  loadRecording,
  markGuideDone,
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

const doneCount = (g: Pick<Guide, "guide" | "progress">) => g.guide.marks.filter((m) => g.progress.marks[m.n]?.done).length;
const progressLine = (g: Pick<Guide, "guide" | "progress">) => `${doneCount(g)} of ${g.guide.marks.length} done`;
const quote = (s: string) => `“${s.trim()}”`;

function where(m: Mark): string {
  const el = m.element ? ` on ${m.element.role}${m.element.label ? ` ${quote(m.element.label)}` : ""}` : "";
  if (m.type === "drawing" && m.bounds) {
    const { x, y, width, height } = m.bounds;
    return `drawing around (${x}, ${y}) → (${x + width}, ${y + height})${el}`;
  }
  return `${m.type} at (${m.point?.x}, ${m.point?.y})${el}`;
}

function describeGuide(g: Guide, marks: Mark[]): string {
  const m = g.manifest;
  const { mode, app, size, stillSize } = g.guide.target;
  const scale = (stillSize.width / size.width).toFixed(3);
  const all = g.guide.marks.length;
  return [
    `# ${m.title}`,
    `Guide ${m.id}, made ${m.createdAt}, ${all} mark${all === 1 ? "" : "s"}, ${progressLine(g)}`,
    `Target: ${mode}${app ? ` of ${app}` : ""}, ${size.width}×${size.height} pt; each still shows the whole target as ${stillSize.width}×${stillSize.height} px (${scale} px per pt).`,
    `Coordinates are points from the target's top-left; multiply by ${scale} to place them on a still.`,
    marks.length < all ? `Showing mark${marks.length === 1 ? "" : "s"} ${marks.map((k) => k.n).join(", ")} of ${all}.` : `All ${all} marks follow.`,
    ...marks.flatMap((k) => {
      const p = g.progress.marks[k.n];
      return [
        "",
        `## Mark ${k.n}: ${p?.done ? `done (by ${p.by}, ${p.at})` : "not done"}`,
        `At ${time(k.at)}, ${where(k)}`,
        `Fix: ${fixOf(k).trim() || "(nothing said or typed)"}`,
        ...(k.typed !== undefined ? [`Typed: ${quote(k.typed)}`] : []),
        `Said: ${k.said.trim() ? quote(k.said) : "(nothing)"}`,
      ];
    }),
  ].join("\n");
}

type Content = ({ type: "text"; text: string } | { type: "image"; data: string; mimeType: string })[];

/** 023: closes the first text block with the result's size, by the manifest tokenEstimate formula: images w×h/750 + text/4. */
export function withEstimate(content: Content, w: number, h: number): Content {
  const chars = content.reduce((n, c) => n + (c.type === "text" ? c.text.length : 0), 0);
  const imgs = content.filter((c) => c.type === "image").length;
  const n = Math.round((imgs * w * h) / 750 + chars / 4);
  const [first, ...rest] = content as [{ type: "text"; text: string }, ...Content];
  return [{ ...first, text: `${first.text}\n\nAbout ${n} tokens in this result (estimate).` }, ...rest];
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
    const { width, height } = r.manifest.capture.frameSize;
    return {
      content: withEstimate(
        [
          { type: "text" as const, text: describe(r, frames.length) },
          ...frames.flatMap((f, i) => [
            { type: "text" as const, text: `Frame ${f.file.slice(7, 11)} at ${time(f.t)} (${f.reason})` },
            { type: "image" as const, data: images[i]!.toString("base64"), mimeType: "image/jpeg" },
          ]),
        ],
        width,
        height,
      ),
    };
  }

  server.registerTool(
    "list_guides",
    {
      title: "List guides",
      description:
        "Lists finished guides made with Recorder, newest first: marks the user clicked or drew on screen, each with what to change.",
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async () => {
      const list = await listGuides(root);
      const lines = await Promise.all(
        list.map(async (m) => {
          const g = await loadGuide(m.id, root);
          const n = g.guide.marks.length;
          return `${m.id}  ${m.createdAt}  ${n} mark${n === 1 ? "" : "s"}  ${progressLine(g)}  ${m.title}`;
        }),
      );
      return { content: [{ type: "text", text: lines.length ? lines.join("\n") : "No guides yet. Make one with Recorder." }] };
    },
  );

  server.registerTool(
    "get_guide",
    {
      title: "Get guide",
      description:
        "Loads one guide: the target, then per mark where it is, the element under it, the fix the user wants, their own words and whether it is done, plus a still of each mark. Omit id for the latest guide; omit marks for all of them.",
      inputSchema: {
        id: z.string().optional().describe("Guide id from list_guides. Omit for the latest."),
        marks: z.array(z.number().int().min(1)).optional().describe("Mark numbers to load, e.g. [2, 3]. Omit for all."),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ id, marks }) => {
      const g = id ? await loadGuide(id, root) : await lastGuide(root);
      if (!g) return { content: [{ type: "text", text: "No guides yet. Make one with Recorder." }], isError: true };
      if (marks?.length) checkMarks(g, marks);
      const chosen = marks?.length ? g.guide.marks.filter((m) => marks.includes(m.n)) : g.guide.marks;
      const stills = await Promise.all(chosen.map((m) => readFile(join(g.dir, m.still))));
      const { width, height } = g.guide.target.stillSize;
      return {
        content: withEstimate(
          [
            { type: "text" as const, text: describeGuide(g, chosen) },
            ...chosen.flatMap((m, i) => [
              { type: "text" as const, text: `Mark ${m.n} still (${m.type} at ${time(m.at)})` },
              { type: "image" as const, data: stills[i]!.toString("base64"), mimeType: "image/jpeg" },
            ]),
          ],
          width,
          height,
        ),
      };
    },
  );

  server.registerTool(
    "mark_guide_done",
    {
      title: "Mark guide marks done",
      description:
        "Records that marks of a guide are done (or not done again), so the user sees progress in Recorder. Writes only the guide's progress.json.",
      inputSchema: {
        id: z.string().describe("Guide id from list_guides or get_guide."),
        marks: z.array(z.number().int().min(1)).min(1).describe("Mark numbers, e.g. [1, 2]."),
        done: z.boolean().default(true).describe("false marks them not done again."),
      },
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    async ({ id, marks, done }) => {
      const g = await markGuideDone(id, marks, done, root);
      const list = marks.join(", ");
      return {
        content: [{ type: "text", text: `Guide ${id}: mark${marks.length === 1 ? "" : "s"} ${list} ${done ? "done" : "not done"}. ${progressLine(g)}.` }],
      };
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
