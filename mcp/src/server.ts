// MCP server over stdio: tools that hand finished recordings and meetings to a coding agent.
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
  type Meeting,
  type Recording,
  checkMarks,
  lastMeeting,
  lastRecording,
  listMeetings,
  listRecordings,
  loadMeeting,
  loadRecording,
  markRecordingDone,
  REDACTED,
  REDACTED_TYPES,
  RecordingError,
  damaged,
  recordingsDir,
} from "./package";
import { projectFolder } from "./project";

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

/** 047: one line on what the user hid with Make Secure, so blurs and placeholders aren't taken for bugs. No line when nothing was hidden. */
function hiddenLine({ redactions = [] }: Pick<Recording["manifest"], "redactions">): string[] {
  const parts = REDACTED_TYPES.flatMap((type) =>
    redactions.filter((r) => r.type === type).map(({ count }) => `${count} ${REDACTED[type][count === 1 ? 0 : 1]}`),
  );
  return parts.length ? [`Hidden on purpose: ${parts.join(", ")}. Blurred or covered areas and [placeholders] are not bugs.`] : [];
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
    `Each mark is a task: a place the user pointed at (click) or drew around (drawing), and the words for it. Coordinates as for clicks; each mark's still follows the key frames, with the mark drawn on it in orange (a ring around a click, the strokes of a drawing). The fainter strokes are earlier drawings (marks before it), shown so the last drawing's still has the whole picture; they are not part of this mark.`,
    shown.length < all ? `Showing mark${shown.length === 1 ? "" : "s"} ${shown.map((k) => k.n).join(", ")} of ${all}.` : `All ${all} marks follow.`,
    ...shown.flatMap((k) => {
      const p = r.progress.marks[k.n];
      const state = !p?.done ? "to do" : p.by === "claude" ? `done by claude, ${p.at}` : "done by user";
      return [
        "",
        `Mark ${k.n} (${k.type}) at ${time(k.t)}: ${state}`,
        `Where: ${where(k)}`,
        `Fix: ${k.fix.trim() || "(none yet: see the still)"}`,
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
    ...hiddenLine(m),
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

/** `audio only`, `screen`, `window` or `area`: what a meeting shared. */
const shared = (m: Meeting["manifest"]) => (m.capture.mode === "none" ? "audio only" : m.capture.mode);

/** Two plain-text lines that open get_meeting, like get_recording's. */
export function meetingHeader(g: Pick<Meeting, "manifest" | "transcript" | "frames">, shown: number): string {
  const m = g.manifest;
  const d = Math.round(m.durationSec);
  const hms = `${Math.floor(d / 3600)}:${String(Math.floor(d / 60) % 60).padStart(2, "0")}:${String(d % 60).padStart(2, "0")}`;
  const app = m.audio.systemApp ? ` (${oneLine(m.audio.systemApp.name)})` : "";
  const total = g.frames.length;
  const frames = !total ? "no frames" : shown < total ? `${shown} of ${total} frames` : `${total} frames`;
  const voice = g.transcript.length ? `voice in ${m.transcription.language}` : "no voice";
  const n = m.speakers?.length;
  const people = n === undefined ? "Me + Others" : n === 0 ? "Me only" : `Me + ${n} other${n === 1 ? "" : "s"}`;
  return [`🤖 Recorder meeting · “${oneLine(m.title)}”`, [hms, shared(m), `${people}${app}`, frames, voice].join(" · ")].join("\n");
}

/** Display names by segment speaker: Me, Others, and each speaker's name or `Speaker <n>` (044). When Others is one
 * app (B-045), `others` and an unnamed speaker read the app's name (`YouTube`; `YouTube <n>` when there are several). */
export function speakerNames(m: Meeting["manifest"]): Record<string, string> {
  const app = m.audio.systemApp ? oneLine(m.audio.systemApp.name) : undefined;
  const several = (m.speakers?.length ?? 0) > 1;
  const names: Record<string, string> = { me: "Me", others: app ?? "Others" };
  m.speakers?.forEach(
    (s, i) => (names[s.id] = s.name?.trim() ? oneLine(s.name) : app ? (several ? `${app} ${i + 1}` : app) : `Speaker ${i + 1}`),
  );
  return names;
}

function describeMeeting(g: Meeting, shown: number): string {
  const m = g.manifest;
  const total = g.frames.length;
  const names = speakerNames(m);
  return [
    meetingHeader(g, shown),
    `id ${m.id}, recorded ${m.createdAt}`,
    ...hiddenLine(m),
    ...(m.speakers ? [`Speakers: ${["me", ...m.speakers.map((s) => s.id)].map((id) => names[id]).join(", ")}`] : []),
    m.speakers
      ? "Me is the user's microphone; the other names are voices of the system audio (the other people on the call), told apart by voice. Times are from the start."
      : "Me is the user's microphone; Others is the system audio (the other people on the call). Times are from the start.",
    "",
    `## Transcript (${m.transcription.model}, ${m.transcription.language})`,
    ...(g.transcript.length
      ? g.transcript.map((s) => `[${clock(s.start)}] ${s.speaker ? (names[s.speaker] ?? s.speaker) : "?"}: ${oneLine(s.text)}`)
      : ["(no speech)"]),
    "",
    "## Key frames",
    !total
      ? "None: nothing was shared (audio only)."
      : shown < total
        ? `Showing ${shown} of ${total} frames (taken when the shared picture changed), evenly spaced; ${total - shown} left out.`
        : `All ${total} frames follow (taken when the shared picture changed).`,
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

/** Status side channel the app watches: `<pid>.json` (who is connected, in which project, what it reads) and `reads.jsonl`. */
export const agentDir = (root: string) => join(dirname(root), "agent");

export type AgentStatus = ReturnType<typeof agentStatus>;

/** Bookkeeping only: every failure is logged to stderr and swallowed so tools never fail because of it. */
export function agentStatus(dir: string, pid = process.pid, project = projectFolder()) {
  const file = join(dir, `${pid}.json`);
  let state = { pid, client: null as string | null, startedAt: now(), reading: null as string | null, project };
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
        await appendFile(join(dir, "reads.jsonl"), JSON.stringify({ id, at: now(), frames, project }) + "\n");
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

  /** Reads `files` of package `id` while the side channel (010) shows it as being read, then logs the read. */
  async function readFiles(id: string, dir: string, files: string[], frames: number): Promise<Buffer[]> {
    await status.write({ reading: id });
    try {
      const data = await Promise.all(files.map((f) => readFile(join(dir, f)).catch(() => Promise.reject(damaged(f)))));
      await status.read(id, frames); // before clearing reading, so the app sees both at once
      return data;
    } finally {
      await status.write({ reading: null });
    }
  }

  async function getRecording(id: string | undefined, chosen: number[] | undefined) {
    const r = id ? await loadRecording(id, root) : await lastRecording(root);
    if (!r) throw new RecordingError("no recordings yet", "Record one with Recorder.");
    if (chosen?.length) checkMarks(r, chosen);
    const marks = chosen?.length ? r.marks.filter((m) => chosen.includes(m.n)) : r.marks;
    const frames = pickEvenly(r.frames, MAX_FRAMES);
    const files = [...frames.map((f) => f.file), ...marks.map((m) => m.still)];
    const data = await readFiles(r.manifest.id, r.dir, files, frames.length);
    const [images, stills] = [data.slice(0, frames.length), data.slice(frames.length)];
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
    "list_meetings",
    {
      title: "List meetings",
      description: "Lists finished meetings (calls recorded with Recorder: a Me / Others transcript and key frames of what was shared), newest first.",
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async () => {
      const lines = (await listMeetings(root)).map((m) => {
        const d = Math.round(m.durationSec);
        const mmss = `${String(Math.floor(d / 60)).padStart(2, "0")}:${String(d % 60).padStart(2, "0")}`;
        return `${m.id}  ${m.createdAt}  ${mmss}  ${shared(m)}  ~${m.tokenEstimate} tokens  ${m.title}`;
      });
      const text = lines.length ? lines.join("\n") : "No meetings yet. Record one with Recorder (Meeting in the capture bar).";
      return { content: [{ type: "text", text }] };
    },
  );

  server.registerTool(
    "get_meeting",
    {
      title: "Get meeting",
      description:
        "Loads one meeting: the transcript with who spoke (Me = the user; the other side of the call as Others, or by speaker name or Speaker n when told apart by voice) and times, and key frames of what was shared as images. Omit id for the latest meeting.",
      inputSchema: { id: z.string().optional().describe("Meeting id from list_meetings. Omit for the latest.") },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ id }) => {
      try {
        const g = id ? await loadMeeting(id, root) : await lastMeeting(root);
        if (!g) throw new RecordingError("no meetings yet", "Record one with Recorder (Meeting in the capture bar).");
        const frames = pickEvenly(g.frames, MAX_FRAMES);
        const images = await readFiles(g.manifest.id, g.dir, frames.map((f) => f.file), frames.length);
        const size = g.manifest.capture.mode === "none" ? { width: 0, height: 0 } : g.manifest.capture.frameSize;
        return {
          content: withEstimate(
            [
              { type: "text", text: describeMeeting(g, frames.length) },
              ...frames.flatMap((f, i) => [
                { type: "text" as const, text: `Frame ${f.file.slice(7, 11)} at ${time(f.t)} (${f.reason})` },
                { type: "image" as const, data: images[i]!.toString("base64"), mimeType: "image/jpeg" },
              ]),
            ],
            size.width,
            size.height,
          ),
        };
      } catch (e) {
        return failure("load the meeting", e);
      }
    },
  );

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
