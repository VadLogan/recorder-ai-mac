// Reader for package format v1 (recordings and meetings; guides are old packages that are only told apart). Hand-written against schema/package-v1.schema.json.
// Zod strips unknown fields, so packages from newer minor versions still load.
import { existsSync } from "node:fs";
import { readdir, readFile, rename, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";

export const SCHEMA_VERSION = 1;
const ULID = /^[0-9A-HJKMNP-TV-Z]{26}$/;

const seconds = z.number().min(0);
const size = z.object({ width: z.number().int().min(1), height: z.number().int().min(1) });

/** 047: what `redactions[].type` can be, in the contract's order, and its words for one and several. */
export const REDACTED = {
  key: ["api key", "api keys"],
  env: ["secret", "secrets"],
  password: ["password", "passwords"],
  email: ["email", "emails"],
  phone: ["phone number", "phone numbers"],
  card: ["card number", "card numbers"],
  custom: ["custom match", "custom matches"],
  area: ["drawn area", "drawn areas"],
} as const;
type RedactedType = keyof typeof REDACTED;
export const REDACTED_TYPES = Object.keys(REDACTED) as RedactedType[];

const Redaction = z.object({ type: z.enum(REDACTED_TYPES), count: z.number().int().min(1) });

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
  counts: z.object({
    frames: z.number().int().min(0),
    clicks: z.number().int().min(0),
    words: z.number().int().min(0),
    marks: z.number().int().min(0).optional(),
  }),
  tokenEstimate: z.number().int().min(0),
  /** 047: missing means never checked, [] checked and nothing hidden. An entry we can't read (a newer type) is skipped: it never fails the package. */
  redactions: z
    .array(z.unknown())
    .optional()
    .catch(undefined)
    .transform((list) => list?.flatMap((r) => Redaction.safeParse(r).data ?? [])),
});

/** Manifest of a meeting (036): a recording's plus `audio`; `capture.mode` `none` (Audio only) has no `rect` or `frameSize`. */
export const MeetingManifest = Manifest.extend({
  kind: z.literal("meeting"),
  capture: z.discriminatedUnion("mode", [
    z.object({ mode: z.literal("none"), displayScale: z.number().positive() }),
    Manifest.shape.capture.extend({ mode: z.enum(["screen", "window", "area"]) }),
  ]),
  audio: z.object({
    microphone: z.boolean(),
    system: z.boolean(),
    systemApp: z.object({ name: z.string().min(1), bundleId: z.string().min(1) }).optional(),
  }),
  /** 044: the other voices in order of first speaking; `name` missing → `Speaker <n>`. */
  speakers: z.array(z.object({ id: z.string().min(1), name: z.string().optional(), talkSec: seconds })).optional(),
});

/** `speaker` is set in meetings: "me", "others" or a speaker id from `speakers` (044); readers accept any string. */
export const Segment = z.object({ start: seconds, end: seconds, text: z.string(), speaker: z.string().optional() });
export const Click = z.object({ t: seconds, x: z.number().min(0), y: z.number().min(0), button: z.enum(["left", "right", "other"]) });
export const CursorSample = z.object({ t: seconds, x: z.number(), y: z.number() });
export const Frame = z.object({ file: z.string().regex(/^frames\/[0-9]{4}\.jpg$/), t: seconds, reason: z.enum(["interval", "click", "scene"]) });

const point = z.object({ x: z.number().min(0), y: z.number().min(0) });

/** One entry of marks.json (032). */
export const Mark = z.object({
  n: z.number().int().min(1),
  type: z.enum(["click", "drawing"]),
  t: seconds,
  point: point.optional(),
  bounds: z.object({ x: z.number().min(0), y: z.number().min(0), width: z.number().min(0), height: z.number().min(0) }).optional(),
  path: z.string().regex(/^strokes\/[1-9][0-9]*\.json$/).optional(),
  element: z.object({ role: z.string().min(1), label: z.string().optional() }).optional(),
  still: z.string().regex(/^stills\/[1-9][0-9]*\.jpg$/),
  said: z.string(),
  typed: z.string().optional(),
  fix: z.string(),
});

const ProgressEntry = z.object({ done: z.boolean(), by: z.enum(["claude", "user"]), at: z.iso.datetime({ offset: true }) });
export const Progress = z.object({ marks: z.record(z.string().regex(/^[1-9][0-9]*$/), ProgressEntry) });

export type Manifest = z.infer<typeof Manifest>;
export type MeetingManifest = z.infer<typeof MeetingManifest>;
export type Mark = z.infer<typeof Mark>;
export type Progress = z.infer<typeof Progress>;
export type Recording = {
  dir: string;
  manifest: Manifest;
  transcript: z.infer<typeof Segment>[];
  clicks: z.infer<typeof Click>[];
  cursor: z.infer<typeof CursorSample>[];
  frames: z.infer<typeof Frame>[];
  /** Empty when the recording has no marks.json. */
  marks: Mark[];
  progress: Progress;
};

export type Meeting = {
  dir: string;
  manifest: MeetingManifest;
  transcript: z.infer<typeof Segment>[];
  /** Empty for Audio only. */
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

class WrongKindError extends Error {
  constructor(readonly kind: string) {
    super(kind);
  }
}

const manifests = { recording: Manifest, meeting: MeetingManifest };
type Kind = keyof typeof manifests;
type ManifestOf<K extends Kind> = z.infer<(typeof manifests)[K]>;

/** Checks version and kind before parsing the rest: a newer major may change any field, and no kind is ever read as another. */
async function readManifest<K extends Kind>(dir: string, want: K): Promise<ManifestOf<K>> {
  const raw = (await readJSON(dir, "manifest")) as { schemaVersion?: unknown; kind?: unknown };
  if (typeof raw?.schemaVersion === "number" && raw.schemaVersion > SCHEMA_VERSION) {
    throw new NewerVersionError(
      `it uses package format v${raw.schemaVersion}, this server reads v${SCHEMA_VERSION}`,
      "Update Recorder.",
    );
  }
  const kind = raw?.kind ?? "recording";
  if (kind !== want) throw new WrongKindError(String(kind));
  return manifests[want].parse(raw) as ManifestOf<K>;
}

/** Ready recordings, newest first. Skips other kinds, `.partial` folders and broken packages; throws on a newer format. */
export const listRecordings = (root = recordingsDir()) => ready("recording", root);

/** Ready meetings, newest first, like listRecordings. */
export const listMeetings = (root = recordingsDir()) => ready("meeting", root);

const ready = async <K extends Kind>(kind: K, root: string) => (await scan(kind, root)).filter((m) => m.status === "ready");

/** The id of the newest ready one, or undefined when there is none. A finished folder is `processing` only while the user makes it
 * secure (047): when that one is newer, say so rather than hand over an older one without a word. */
async function newestId(kind: Kind, root: string): Promise<string | undefined> {
  const newest = (await scan(kind, root)).find((m) => m.status !== "failed");
  if (newest?.status === "processing")
    throw new RecordingError(
      "the newest one is being made secure",
      "Finish or cancel it in Recorder, then run this again. For an older one, pass its id.",
    );
  return newest?.id;
}

/** Every finished folder of `kind`, whatever its status, newest first. */
async function scan<K extends Kind>(kind: K, root: string): Promise<ManifestOf<K>[]> {
  const entries = await readdir(root, { withFileTypes: true }).catch((e) => {
    if (e.code === "ENOENT") return [];
    throw e;
  });
  const found: ManifestOf<K>[] = [];
  for (const e of entries) {
    if (!e.isDirectory() || !ULID.test(e.name)) continue;
    try {
      const m = await readManifest(join(root, e.name), kind);
      if (m.id === e.name) found.push(m);
    } catch (err) {
      if (err instanceof NewerVersionError) throw err;
    }
  }
  return found.sort((a, b) => (a.id < b.id ? 1 : -1)); // ULIDs sort by time
}

/** The ready manifest of `id`. `id` is checked against the ULID pattern, so it can't escape `root`. Errors are 020's two-line reasons. */
async function loadManifest<K extends Kind>(id: string, root: string, kind: K) {
  const useList = `Use an id from list_${kind}s.`;
  if (!ULID.test(id)) throw new RecordingError(`“${id}” isn't a ${kind} id`, useList);
  const dir = join(root, id);
  const manifest = await readManifest(dir, kind).catch((e) => {
    if (e.code === "ENOENT") throw new RecordingError(`no ${kind} with id ${id}`, useList);
    if (e instanceof WrongKindError) throw new RecordingError(`${id} is a ${e.kind}, not a ${kind}`, useList);
    throw e instanceof RecordingError ? e : damaged("manifest.json");
  });
  if (manifest.status !== "ready")
    throw new RecordingError(`it is still ${manifest.status}`, "Wait for Recorder to finish, or pick another.");
  return { dir, manifest };
}

/** Loads one ready recording. */
export async function loadRecording(id: string, root = recordingsDir()): Promise<Recording> {
  const { dir, manifest } = await loadManifest(id, root, "recording");
  const part = parts(dir);
  const [transcript, clicks, cursor, frames, marks, progress] = await Promise.all([
    part("transcript", Segment),
    part("clicks", Click),
    part("cursor", CursorSample),
    part("frames", Frame),
    part("marks", Mark).catch((e) => (existsSync(join(dir, "marks.json")) ? Promise.reject(e) : [])),
    readProgress(dir).catch(() => Promise.reject(damaged("progress.json"))),
  ]);
  return { dir, manifest, transcript, clicks, cursor, frames, marks, progress };
}

/** Reads `<name>.json` as an array of `item`; any failure is "damaged". */
const parts =
  (dir: string) =>
  <T>(name: string, item: z.ZodType<T>) =>
    readJSON(dir, name)
      .then((v) => z.array(item).parse(v))
      .catch(() => Promise.reject(damaged(`${name}.json`)));

/** Loads one ready meeting. Audio only has no frames.json. */
export async function loadMeeting(id: string, root = recordingsDir()): Promise<Meeting> {
  const { dir, manifest } = await loadManifest(id, root, "meeting");
  const part = parts(dir);
  const [transcript, frames] = await Promise.all([
    part("transcript", Segment),
    manifest.capture.mode === "none" ? [] : part("frames", Frame),
  ]);
  return { dir, manifest, transcript, frames };
}

/** The newest ready meeting, or undefined when there is none. Throws while a newer one is being made secure. */
export async function lastMeeting(root = recordingsDir()): Promise<Meeting | undefined> {
  const id = await newestId("meeting", root);
  return id ? loadMeeting(id, root) : undefined;
}

/** The newest ready recording, like lastMeeting. */
export async function lastRecording(root = recordingsDir()): Promise<Recording | undefined> {
  const id = await newestId("recording", root);
  return id ? loadRecording(id, root) : undefined;
}

/** progress.json, read fresh every time: the app and mark_recording_done both write it. Missing means nothing is done. */
export async function readProgress(dir: string): Promise<Progress> {
  return Progress.parse(
    await readJSON(dir, "progress").catch((e) => {
      if (e.code === "ENOENT") return { marks: {} };
      throw e;
    }),
  );
}

/** Throws unless the recording has marks and every number names one of them. */
export function checkMarks(r: Recording, marks: number[]) {
  const all = r.marks.length;
  if (!all) throw new RecordingError(`recording ${r.manifest.id} has no marks`, "Omit marks to load the whole recording.");
  const known = new Set(r.marks.map((m) => m.n));
  const unknown = marks.filter((n) => !known.has(n));
  if (unknown.length) {
    throw new RecordingError(`recording ${r.manifest.id} has no mark ${unknown.join(", ")}; it has marks 1–${all}`, `Pick marks from 1 to ${all}.`);
  }
}

/**
 * Sets `done` for the given marks, by claude, now. Writes only progress.json (temp file + rename, so readers never
 * see half a file) and keeps entries for other marks.
 */
// ponytail: read-merge-write without a lock; a user tick in the app landing in the same millisecond can be lost. Add a lock file if that ever shows up.
export async function markRecordingDone(id: string, marks: number[], done: boolean, root = recordingsDir(), at = new Date()) {
  const r = await loadRecording(id, root);
  checkMarks(r, marks);
  const stamp = at.toISOString().replace(/\.\d+Z$/, "Z");
  const progress = { marks: { ...r.progress.marks } };
  for (const n of marks) progress.marks[String(n)] = { done, by: "claude", at: stamp };
  const file = join(r.dir, "progress.json");
  await writeFile(`${file}.tmp`, JSON.stringify(progress, null, 2) + "\n");
  await rename(`${file}.tmp`, file);
  return { ...r, progress };
}
