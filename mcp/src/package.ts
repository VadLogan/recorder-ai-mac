// Reader for package format v1. Hand-written against schema/package-v1.schema.json.
// Zod strips unknown fields, so packages from newer minor versions still load.
import { readdir, readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { z } from "zod";

export const SCHEMA_VERSION = 1;
const ULID = /^[0-9A-HJKMNP-TV-Z]{26}$/;

const seconds = z.number().min(0);
const size = z.object({ width: z.number().int().min(1), height: z.number().int().min(1) });

export const Manifest = z.object({
  schemaVersion: z.literal(SCHEMA_VERSION),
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

async function readManifest(dir: string): Promise<Manifest> {
  const raw = (await readJSON(dir, "manifest")) as { schemaVersion?: unknown };
  if (typeof raw?.schemaVersion === "number" && raw.schemaVersion > SCHEMA_VERSION) {
    throw new NewerVersionError(
      `it uses package format v${raw.schemaVersion}, this server reads v${SCHEMA_VERSION}`,
      "Update Recorder.",
    );
  }
  return Manifest.parse(raw);
}

/** Ready recordings, newest first. Skips `.partial` folders and broken packages; throws on a newer format. */
export async function listRecordings(root = recordingsDir()): Promise<Manifest[]> {
  const entries = await readdir(root, { withFileTypes: true }).catch((e) => {
    if (e.code === "ENOENT") return [];
    throw e;
  });
  const manifests: Manifest[] = [];
  for (const e of entries) {
    if (!e.isDirectory() || !ULID.test(e.name)) continue;
    try {
      const m = await readManifest(join(root, e.name));
      if (m.status === "ready" && m.id === e.name) manifests.push(m);
    } catch (err) {
      if (err instanceof NewerVersionError) throw err;
    }
  }
  return manifests.sort((a, b) => (a.id < b.id ? 1 : -1)); // ULIDs sort by time
}

/** Loads one ready recording. `id` is checked against the ULID pattern, so it can't escape `root`. */
export async function loadRecording(id: string, root = recordingsDir()): Promise<Recording> {
  const useList = "Use an id from list_recordings.";
  if (!ULID.test(id)) throw new RecordingError(`“${id}” isn't a recording id`, useList);
  const dir = join(root, id);
  const manifest = await readManifest(dir).catch((e) => {
    if (e.code === "ENOENT") throw new RecordingError(`no recording with id ${id}`, useList);
    throw e instanceof RecordingError ? e : damaged("manifest.json");
  });
  if (manifest.status !== "ready")
    throw new RecordingError(`it is still ${manifest.status}`, "Wait for Recorder to finish, or pick another.");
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
