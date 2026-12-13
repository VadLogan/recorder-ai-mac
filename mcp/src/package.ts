// Reader for package format v1 (recordings and guides). Hand-written against schema/package-v1.schema.json.
// Zod strips unknown fields, so packages from newer minor versions still load.
import { readdir, readFile, rename, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";

export const SCHEMA_VERSION = 1;
const ULID = /^[0-9A-HJKMNP-TV-Z]{26}$/;

const seconds = z.number().min(0);
const size = z.object({ width: z.number().int().min(1), height: z.number().int().min(1) });

export const Manifest = z.object({
  schemaVersion: z.literal(SCHEMA_VERSION),
  kind: z.literal("recording").optional(),
  id: z.string().regex(ULID),
  title: z.string().min(1),
  createdAt: z.iso.datetime({ offset: true }),
  durationSec: seconds,
  status: z.enum(["processing", "ready", "failed"]),
  capture: z.object({
    mode: z.enum(["screen", "window", "area"]),
    rect: z.object({ x: z.number(), y: z.number(), width: z.number().positive(), height: z.number().positive() }),
    displayScale: z.number().positive(),
    frameSize: size,
  }),
  transcription: z.object({ model: z.string().min(1), language: z.string().min(2) }),
  counts: z.object({ frames: z.number().int().min(0), clicks: z.number().int().min(0), words: z.number().int().min(0) }),
  tokenEstimate: z.number().int().min(0),
});

export const Segment = z.object({ start: seconds, end: seconds, text: z.string() });
export const Click = z.object({ t: seconds, x: z.number().min(0), y: z.number().min(0), button: z.enum(["left", "right", "other"]) });
export const CursorSample = z.object({ t: seconds, x: z.number(), y: z.number() });
export const Frame = z.object({ file: z.string().regex(/^frames\/[0-9]{4}\.jpg$/), t: seconds, reason: z.enum(["interval", "click", "scene"]) });

export type Manifest = z.infer<typeof Manifest>;
export type Recording = {
  dir: string;
  manifest: Manifest;
  transcript: z.infer<typeof Segment>[];
  clicks: z.infer<typeof Click>[];
  cursor: z.infer<typeof CursorSample>[];
  frames: z.infer<typeof Frame>[];
};

/** A failure we can explain: `reason` and `todo` become the two lines of the tool's error (020). */
export class RecordingError extends Error {
  constructor(
    readonly reason: string,
    readonly todo: string,
  ) {
    super(`${reason}. ${todo}`);
  }
}

export class NewerVersionError extends RecordingError {}

export const damaged = (file: string) => new RecordingError(`the package is damaged (${file})`, "Record it again, or pick another.");

export function recordingsDir(): string {
  return process.env.RECORDER_DIR ?? join(homedir(), "Library/Application Support/Recorder/recordings");
}

async function readJSON(dir: string, name: string): Promise<unknown> {
  return JSON.parse(await readFile(join(dir, `${name}.json`), "utf8"));
}

type ManifestOf = { recording: Manifest; guide: GuideManifest };
type Kind = keyof ManifestOf;

class WrongKindError extends Error {}

/** Checks version and kind before parsing the rest: a newer major may change any field, and a guide is never read as a recording. */
async function readManifest<K extends Kind>(dir: string, kind: K): Promise<ManifestOf[K]> {
  const raw = (await readJSON(dir, "manifest")) as { schemaVersion?: unknown; kind?: unknown };
  if (typeof raw?.schemaVersion === "number" && raw.schemaVersion > SCHEMA_VERSION) {
    throw new NewerVersionError(
      `it uses package format v${raw.schemaVersion}, this server reads v${SCHEMA_VERSION}`,
      "Update Recorder.",
    );
  }
  if ((raw?.kind ?? "recording") !== kind) throw new WrongKindError(`${dir} is not a ${kind}`);
  return (kind === "guide" ? GuideManifest : Manifest).parse(raw) as ManifestOf[K];
}

/** Ready packages of one kind, newest first. Skips `.partial` folders, other kinds and broken packages; throws on a newer format. */
async function list<K extends Kind>(root: string, kind: K) {
  const entries = await readdir(root, { withFileTypes: true }).catch((e) => {
    if (e.code === "ENOENT") return [];
    throw e;
  });
  const manifests: ManifestOf[K][] = [];
  for (const e of entries) {
    if (!e.isDirectory() || !ULID.test(e.name)) continue;
    try {
      const m = await readManifest(join(root, e.name), kind);
      if (m.status === "ready" && m.id === e.name) manifests.push(m);
    } catch (err) {
      if (err instanceof NewerVersionError) throw err;
    }
  }
  return manifests.sort((a, b) => (a.id < b.id ? 1 : -1)); // ULIDs sort by time
}

/** The ready manifest of `id`. `id` is checked against the ULID pattern, so it can't escape `root`. Errors are 020's two-line reasons. */
async function loadManifest<K extends Kind>(id: string, root: string, kind: K) {
  const useList = `Use an id from list_${kind}s.`;
  if (!ULID.test(id)) throw new RecordingError(`“${id}” isn't a ${kind} id`, useList);
  const dir = join(root, id);
  const manifest = await readManifest(dir, kind).catch((e) => {
    if (e.code === "ENOENT") throw new RecordingError(`no ${kind} with id ${id}`, useList);
    if (e instanceof WrongKindError) throw new RecordingError(`${id} is a ${kind === "guide" ? "recording" : "guide"}, not a ${kind}`, useList);
    throw e instanceof RecordingError ? e : damaged("manifest.json");
  });
  if (manifest.status !== "ready")
    throw new RecordingError(`it is still ${manifest.status}`, "Wait for Recorder to finish, or pick another.");
  return { dir, manifest };
}

/** Ready recordings, newest first. Skips guides, `.partial` folders and broken packages; throws on a newer format. */
export async function listRecordings(root = recordingsDir()): Promise<Manifest[]> {
  return list(root, "recording");
}

/** Loads one ready recording. */
export async function loadRecording(id: string, root = recordingsDir()): Promise<Recording> {
  const { dir, manifest } = await loadManifest(id, root, "recording");
  const part = <T>(name: string, item: z.ZodType<T>) =>
    readJSON(dir, name)
      .then((v) => z.array(item).parse(v))
      .catch(() => Promise.reject(damaged(`${name}.json`)));
  const [transcript, clicks, cursor, frames] = await Promise.all([
    part("transcript", Segment),
    part("clicks", Click),
    part("cursor", CursorSample),
    part("frames", Frame),
  ]);
  return { dir, manifest, transcript, clicks, cursor, frames };
}

/** The newest ready recording, or undefined when there is none. */
export async function lastRecording(root = recordingsDir()): Promise<Recording | undefined> {
  const [newest] = await listRecordings(root);
  return newest && loadRecording(newest.id, root);
}

// Guides (014): one still per mark, no video.

export const GuideManifest = z.object({
  schemaVersion: z.literal(SCHEMA_VERSION),
  kind: z.literal("guide"),
  id: z.string().regex(ULID),
  title: z.string().min(1),
  createdAt: z.iso.datetime({ offset: true }),
  status: z.enum(["processing", "ready", "failed"]),
});

const point = z.object({ x: z.number().min(0), y: z.number().min(0) });

export const Mark = z.object({
  n: z.number().int().min(1),
  type: z.enum(["click", "drawing", "label"]),
  at: seconds,
  point: point.optional(),
  bounds: z.object({ x: z.number().min(0), y: z.number().min(0), width: z.number().min(0), height: z.number().min(0) }).optional(),
  path: z.string().regex(/^strokes\/[1-9][0-9]*\.json$/).optional(),
  element: z.object({ role: z.string().min(1), label: z.string().optional() }).optional(),
  still: z.string().regex(/^stills\/[1-9][0-9]*\.jpg$/),
  said: z.string(),
  typed: z.string().optional(),
  fix: z.string().optional(),
});

export const GuideFile = z.object({
  target: z.object({
    mode: z.enum(["window", "area", "screen"]),
    app: z.string().min(1).optional(),
    size: z.object({ width: z.number().positive(), height: z.number().positive() }),
    stillSize: size,
  }),
  marks: z.array(Mark).min(1),
});

const ProgressEntry = z.object({ done: z.boolean(), by: z.enum(["claude", "user"]), at: z.iso.datetime({ offset: true }) });
export const Progress = z.object({ marks: z.record(z.string().regex(/^[1-9][0-9]*$/), ProgressEntry) });

export type GuideManifest = z.infer<typeof GuideManifest>;
export type Mark = z.infer<typeof Mark>;
export type Progress = z.infer<typeof Progress>;
export type Guide = { dir: string; manifest: GuideManifest; guide: z.infer<typeof GuideFile>; progress: Progress };

/** The desired fix: `fix`, else the label text, else the words said. */
export const fixOf = (m: Mark) => m.fix ?? m.typed ?? m.said;

/** progress.json, read fresh every time: the app and mark_guide_done both write it. Missing means nothing is done. */
export async function readProgress(dir: string): Promise<Progress> {
  return Progress.parse(
    await readJSON(dir, "progress").catch((e) => {
      if (e.code === "ENOENT") return { marks: {} };
      throw e;
    }),
  );
}

/** Ready guides, newest first. Skips recordings, `.partial` folders and broken packages; throws on a newer format. */
export async function listGuides(root = recordingsDir()): Promise<GuideManifest[]> {
  return list(root, "guide");
}

/** Loads one ready guide with its current progress. */
export async function loadGuide(id: string, root = recordingsDir()): Promise<Guide> {
  const { dir, manifest } = await loadManifest(id, root, "guide");
  const [guide, progress] = await Promise.all([readJSON(dir, "guide").then((v) => GuideFile.parse(v)), readProgress(dir)]);
  return { dir, manifest, guide, progress };
}

/** The newest ready guide, or undefined when there is none. */
export async function lastGuide(root = recordingsDir()): Promise<Guide | undefined> {
  const [newest] = await listGuides(root);
  return newest && loadGuide(newest.id, root);
}

/** Throws unless every number names a mark of the guide. */
export function checkMarks(g: Guide, marks: number[]) {
  const known = new Set(g.guide.marks.map((m) => m.n));
  const unknown = marks.filter((n) => !known.has(n));
  const all = g.guide.marks.length;
  if (unknown.length) {
    throw new RecordingError(`guide ${g.manifest.id} has no mark ${unknown.join(", ")}; it has marks 1–${all}`, `Pick marks from 1 to ${all}.`);
  }
}

/**
 * Sets `done` for the given marks, by claude, now. Writes only progress.json (temp file + rename, so readers never
 * see half a file) and keeps entries for other marks.
 */
// ponytail: read-merge-write without a lock; a user tick in the app landing in the same millisecond can be lost. Add a lock file if that ever shows up.
export async function markGuideDone(id: string, marks: number[], done: boolean, root = recordingsDir(), at = new Date()) {
  const g = await loadGuide(id, root);
  checkMarks(g, marks);
  const stamp = at.toISOString().replace(/\.\d+Z$/, "Z");
  const progress = { marks: { ...g.progress.marks } };
  for (const n of marks) progress.marks[String(n)] = { done, by: "claude", at: stamp };
  const file = join(g.dir, "progress.json");
  await writeFile(`${file}.tmp`, JSON.stringify(progress, null, 2) + "\n");
  await rename(`${file}.tmp`, file);
  return { ...g, progress };
}
