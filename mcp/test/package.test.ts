import { describe, expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { cp, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { NewerVersionError, lastRecording, listRecordings, loadRecording } from "../src/package";

const FIXTURE = join(import.meta.dir, "../../schema/fixtures/sample-recording");
const FIXTURE_ID = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";

/** Copies the golden fixture into `root/<folder>` with manifest fields overridden. */
async function addPackage(root: string, folder: string, manifest: Record<string, unknown> = {}) {
  const dir = join(root, folder);
  await cp(FIXTURE, dir, { recursive: true });
  const m = JSON.parse(await readFile(join(dir, "manifest.json"), "utf8"));
  await writeFile(join(dir, "manifest.json"), JSON.stringify({ ...m, id: folder, ...manifest }));
  return dir;
}

const tempRoot = () => mkdtemp(join(tmpdir(), "recorder-"));

test("golden fixture loads", async () => {
  const root = await tempRoot();
  await addPackage(root, FIXTURE_ID);
  const r = await loadRecording(FIXTURE_ID, root);
  expect(r.manifest.title).toBe("The sign-up form shows undefined instead of an error");
  expect(r.transcript).toHaveLength(4);
  expect(r.clicks).toHaveLength(r.manifest.counts.clicks);
  expect(r.frames.map((f) => f.reason)).toEqual(["interval", "click", "click", "interval"]);
  expect(r.cursor.length).toBeGreaterThan(0);
});

test("unknown fields are ignored", async () => {
  const root = await tempRoot();
  await addPackage(root, FIXTURE_ID, { futureField: { a: 1 } });
  expect((await loadRecording(FIXTURE_ID, root)).manifest).not.toHaveProperty("futureField");
});

test("list is newest first and skips partial, unfinished and broken packages", async () => {
  const root = await tempRoot();
  const [older, newer] = ["01JEB5R2X0Q8M4N7T9V3W6Y1ZK", "01M93Q3JZY3Z971N6JFJS90DC6"];
  await addPackage(root, older);
  await addPackage(root, newer);
  await addPackage(root, `.${"01M93Q3JZY3Z971N6JFJS90DC7"}.partial`, { id: "01M93Q3JZY3Z971N6JFJS90DC7" });
  await addPackage(root, "01M93Q3JZY3Z971N6JFJS90DC8", { status: "processing" });
  await addPackage(root, "01M93Q3JZY3Z971N6JFJS90DC9", { status: "failed" });
  await addPackage(root, "01M93Q3JZY3Z971N6JFJS90DCA", { title: "" });
  await addPackage(root, "not-a-recording");

  expect((await listRecordings(root)).map((m) => m.id)).toEqual([newer, older]);
  await expect(lastRecording(root)).rejects.toThrow(/being made secure/); // …DC8 (047)
  await rm(join(root, "01M93Q3JZY3Z971N6JFJS90DC8"), { recursive: true });
  expect((await lastRecording(root))?.manifest.id).toBe(newer);
});

test("missing folder lists nothing", async () => {
  expect(await listRecordings(join(tmpdir(), "does-not-exist-recorder"))).toEqual([]);
  expect(await lastRecording(join(tmpdir(), "does-not-exist-recorder"))).toBeUndefined();
});

test("newer schemaVersion asks to update", async () => {
  const root = await tempRoot();
  await addPackage(root, FIXTURE_ID, { schemaVersion: 2 });
  await expect(listRecordings(root)).rejects.toThrow(NewerVersionError);
  await expect(loadRecording(FIXTURE_ID, root)).rejects.toThrow(/Update Recorder/);
});

test("load rejects bad ids, unknown ids and unfinished recordings", async () => {
  const root = await tempRoot();
  await addPackage(root, FIXTURE_ID, { status: "processing" });
  await expect(loadRecording("../../etc", root)).rejects.toThrow(/isn.t a recording id/);
  await expect(loadRecording("01M93Q3JZY3Z971N6JFJS90DC6", root)).rejects.toThrow(/no recording with id/);
  await expect(loadRecording(FIXTURE_ID, root)).rejects.toThrow(/still processing/);
});

// Real packages written by the app on this Mac. Skipped where there are none (CI).
const REAL = join(homedir(), "Library/Application Support/Recorder/recordings");
describe.skipIf(!existsSync(REAL))("real packages", () => {
  test("every ready package loads and matches its counts", async () => {
    const list = await listRecordings(REAL);
    for (const { id } of list) {
      const r = await loadRecording(id, REAL);
      expect(r.frames).toHaveLength(r.manifest.counts.frames);
      expect(r.clicks).toHaveLength(r.manifest.counts.clicks);
      for (const f of r.frames) expect(existsSync(join(r.dir, f.file))).toBe(true);
    }
  });
});
