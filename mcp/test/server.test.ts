import { expect, spyOn, test } from "bun:test";
import { chmod, cp, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { type AgentStatus, MAX_FRAMES, agentDir, agentStatus, createServer, header, pickEvenly } from "../src/server";

const FIXTURE = join(import.meta.dir, "../../schema/fixtures/sample-recording");
const ID = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";

async function connect(root: string, status?: AgentStatus) {
  const [a, b] = InMemoryTransport.createLinkedPair();
  await createServer(root, status).connect(a);
  const client = new Client({ name: "claude-code", version: "0" });
  await client.connect(b);
  return client;
}

async function rootWithFixture(frameCount?: number) {
  const root = await mkdtemp(join(tmpdir(), "recorder-"));
  const dir = join(root, ID);
  await cp(FIXTURE, dir, { recursive: true });
  if (frameCount) {
    const frames = Array.from({ length: frameCount }, (_, i) => ({ file: "frames/0001.jpg", t: i, reason: "interval" }));
    await writeFile(join(dir, "frames.json"), JSON.stringify(frames));
  }
  return root;
}

const texts = (r: any) => r.content.filter((c: any) => c.type === "text").map((c: any) => c.text as string);
const images = (r: any) => r.content.filter((c: any) => c.type === "image");

test("pickEvenly keeps first and last and spreads the rest", () => {
  const xs = Array.from({ length: 50 }, (_, i) => i);
  expect(pickEvenly(xs, 5)).toEqual([0, 12, 25, 37, 49]);
  expect(pickEvenly(xs, 1)).toEqual([0]);
  expect(pickEvenly([1, 2], 5)).toEqual([1, 2]);
  expect(new Set(pickEvenly(xs, 20)).size).toBe(20);
});

test("every tool but mark_guide_done is read-only", async () => {
  const { tools } = await (await connect(await rootWithFixture())).listTools();
  expect(tools.map((t) => t.name).sort()).toEqual(["get_guide", "get_recording", "list_guides", "list_recordings", "mark_guide_done"]);
  expect(tools.filter((t) => !t.annotations?.readOnlyHint).map((t) => t.name)).toEqual(["mark_guide_done"]);
});

test("list_recordings shows the fixture", async () => {
  const r = await (await connect(await rootWithFixture())).callTool({ name: "list_recordings" });
  expect(texts(r)[0]).toContain(`${ID}  2026-12-05T14:12:00Z  00:24.0  ~2331 tokens  The sign-up form`);
});

test("get_recording without id returns the latest with transcript, clicks and all frames", async () => {
  const root = await rootWithFixture();
  const r = await (await connect(root)).callTool({ name: "get_recording", arguments: {} });
  const [head, ...labels] = texts(r);
  const lines = head.split("\n");
  expect(lines[0]).toBe("🤖 Recorder · “The sign-up form shows undefined instead of an error”");
  expect(lines[1]).toBe("0:24 · 4 frames · 2 clicks · voice in en");
  expect(lines[2]).toBe(`id ${ID}, recorded 2026-12-05T14:12:00Z`);
  expect(lines.some((l: string) => l.startsWith("# "))).toBe(false);
  expect(lines.slice(0, 3).join("\n")).not.toMatch(/tokens/);
  expect(head).toContain("[00:04.0–00:09.5] I type a password that is too short and click Create account.");
  expect(head).toContain("[00:08.9] left at (380, 310)");
  expect(head).toContain("All 4 frames follow.");
  expect(labels).toEqual([
    "Frame 0001 at 00:00.0 (interval)",
    "Frame 0002 at 00:09.2 (click)",
    "Frame 0003 at 00:12.7 (click)",
    "Frame 0004 at 00:20.0 (interval)",
  ]);
  const jpeg = await readFile(join(FIXTURE, "frames/0001.jpg"));
  expect(images(r)[0]).toEqual({ type: "image", data: jpeg.toString("base64"), mimeType: "image/jpeg" });
});

test("get_recording caps frames and says how many were left out", async () => {
  const r = await (await connect(await rootWithFixture(45))).callTool({ name: "get_recording", arguments: { id: ID } });
  expect(images(r)).toHaveLength(MAX_FRAMES);
  expect(texts(r)[0]).toContain(`Showing ${MAX_FRAMES} of 45 frames, evenly spaced; ${45 - MAX_FRAMES} left out.`);
});

// 023: the first block ends with the result's estimated size; frames are 760×560 px in the fixture.
const estimateOf = (r: any) => Number(/\n\nAbout (\d+) tokens in this result \(estimate\)\.$/.exec(texts(r)[0])?.[1]);
const expected = (r: any, w: number, h: number) =>
  Math.round((images(r).length * w * h) / 750 + texts(r).join("").replace(/\n\nAbout \d+ tokens in this result \(estimate\)\./, "").length / 4);

test("get_recording ends its first block with the estimate for all frames, and for frames left out", async () => {
  const all = await (await connect(await rootWithFixture())).callTool({ name: "get_recording", arguments: {} });
  expect(estimateOf(all)).toBe(expected(all, 760, 560));
  const capped = await (await connect(await rootWithFixture(45))).callTool({ name: "get_recording", arguments: { id: ID } });
  expect(estimateOf(capped)).toBe(expected(capped, 760, 560));
  expect(estimateOf(capped)).toBeGreaterThan(Math.round((MAX_FRAMES * 760 * 560) / 750));
  expect(estimateOf(capped)).toBeLessThan(Math.round((45 * 760 * 560) / 750));
});

const rec = (o: any = {}) =>
  ({
    manifest: { title: "T", durationSec: 83.6, transcription: { language: "uk" }, ...o.manifest },
    transcript: o.transcript ?? [{}],
    clicks: o.clicks ?? [{}],
    frames: o.frames ?? [{}, {}, {}],
  }) as any;

test("header line 2 variants and a messy title", () => {
  expect(header(rec(), 3).split("\n")[1]).toBe("1:24 · 3 frames · 1 clicks · voice in uk");
  expect(header(rec(), 2).split("\n")[1]).toBe("1:24 · 2 of 3 frames · 1 clicks · voice in uk");
  expect(header(rec({ clicks: [], transcript: [] }), 3).split("\n")[1]).toBe("1:24 · 3 frames · no clicks · no voice");
  const h = header(rec({ manifest: { title: 'Fix "Save"\r\n  button\nnow' } }), 3);
  expect(h.split("\n")[0]).toBe('🤖 Recorder · “Fix "Save" button now”');
  expect(h.split("\n")).toHaveLength(2);
});

// Errors (020): isError and exactly two lines, `🤖 Recorder · couldn't load the recording: <reason>` / `<what to do>`.
async function errorOf(root: string, id?: string) {
  const r = await (await connect(root)).callTool({ name: "get_recording", arguments: id ? { id } : {} });
  expect(r.isError).toBe(true);
  expect(r.content as unknown[]).toHaveLength(1);
  return texts(r)[0]!.split("\n");
}
const E = "🤖 Recorder · couldn't load the recording: ";
const manifestPath = (root: string) => join(root, ID, "manifest.json");
const editManifest = async (root: string, patch: object) =>
  writeFile(manifestPath(root), JSON.stringify({ ...JSON.parse(await readFile(manifestPath(root), "utf8")), ...patch }));

test("error: library empty", async () => {
  const lines = await errorOf(await mkdtemp(join(tmpdir(), "recorder-")));
  expect(lines).toEqual([`${E}no recordings yet`, "Record one with Recorder."]);
  expect(lines.join("\n")).toMatch(/no recordings yet/i);
});

test("error: not a recording id", async () => {
  expect(await errorOf(await rootWithFixture(), "../x")).toEqual([`${E}“../x” isn't a recording id`, "Use an id from list_recordings."]);
});

test("error: no such id", async () => {
  const other = "01JEB5R2X0Q8M4N7T9V3W6Y1ZZ";
  expect(await errorOf(await rootWithFixture(), other)).toEqual([`${E}no recording with id ${other}`, "Use an id from list_recordings."]);
});

test("error: not ready", async () => {
  const root = await rootWithFixture();
  await editManifest(root, { status: "processing" });
  expect(await errorOf(root, ID)).toEqual([`${E}it is still processing`, "Wait for Recorder to finish, or pick another."]);
});

test("error: newer package format", async () => {
  const root = await rootWithFixture();
  await editManifest(root, { schemaVersion: 2 });
  expect(await errorOf(root)).toEqual([`${E}it uses package format v2, this server reads v1`, "Update Recorder."]);
});

test("error: damaged package (bad JSON, schema mismatch, missing frame file)", async () => {
  const todo = "Record it again, or pick another.";
  let root = await rootWithFixture();
  await writeFile(manifestPath(root), "{ not json");
  expect(await errorOf(root, ID)).toEqual([`${E}the package is damaged (manifest.json)`, todo]);
  root = await rootWithFixture();
  await writeFile(join(root, ID, "clicks.json"), JSON.stringify([{ t: -1 }]));
  expect(await errorOf(root)).toEqual([`${E}the package is damaged (clicks.json)`, todo]);
  root = await rootWithFixture();
  await rm(join(root, ID, "frames/0002.jpg"));
  expect(await errorOf(root)).toEqual([`${E}the package is damaged (frames/0002.jpg)`, todo]);
});

test("error: anything else thrown", async () => {
  const root = join(await mkdtemp(join(tmpdir(), "recorder-")), "file");
  await writeFile(root, ""); // readdir on a file: ENOTDIR
  const lines = await errorOf(root);
  expect(lines[0]).toBe(`${E}unexpected error`);
  expect(lines[1]).toContain("ENOTDIR");
  expect(lines).toHaveLength(2);
});

// Agent status side channel (010). Recordings live in <tmp>/recordings, status in <tmp>/agent.
async function statusSetup() {
  const base = await mkdtemp(join(tmpdir(), "recorder-"));
  const root = join(base, "recordings");
  await cp(FIXTURE, join(root, ID), { recursive: true });
  const dir = agentDir(root);
  const status = agentStatus(dir, 4242);
  const writes: unknown[] = [];
  const write = status.write;
  status.write = (p) => (writes.push(p), write(p));
  const client = await connect(root, status);
  await Bun.sleep(20); // let the initialize write land
  return { root, dir, status, writes, client };
}
const readStatus = async (dir: string) => JSON.parse(await readFile(join(dir, "4242.json"), "utf8"));

test("status file is written on initialize with the client name", async () => {
  const { dir } = await statusSetup();
  const s = await readStatus(dir);
  expect(s).toMatchObject({ pid: 4242, client: "claude-code", reading: null });
  expect(s.startedAt).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
});

test("get_recording sets reading, clears it and appends to reads.jsonl", async () => {
  const { dir, client, writes } = await statusSetup();
  const r = await client.callTool({ name: "get_recording", arguments: {} });
  expect(r.isError).toBeFalsy();
  expect(writes.slice(-2)).toEqual([{ reading: ID }, { reading: null }]);
  expect((await readStatus(dir)).reading).toBeNull();
  const lines = (await readFile(join(dir, "reads.jsonl"), "utf8")).trim().split("\n").map((l) => JSON.parse(l));
  expect(lines).toHaveLength(1);
  expect(lines[0]).toMatchObject({ id: ID, frames: 4 });
});

test("a failing get_recording clears reading and logs no read", async () => {
  const { root, dir, client, writes } = await statusSetup();
  await rm(join(root, ID, "frames/0002.jpg"));
  const r = await client.callTool({ name: "get_recording", arguments: { id: ID } });
  expect(r.isError).toBe(true);
  expect(writes.slice(-2)).toEqual([{ reading: ID }, { reading: null }]);
  expect((await readStatus(dir)).reading).toBeNull();
  expect(await readFile(join(dir, "reads.jsonl"), "utf8").catch(() => "none")).toBe("none");
});

test("an unwritable agent folder doesn't break tools", async () => {
  const { dir, client } = await statusSetup();
  await rm(dir, { recursive: true, force: true });
  await mkdir(dir);
  const err = spyOn(console, "error").mockImplementation(() => {});
  await chmod(dir, 0o500);
  try {
    const list = await client.callTool({ name: "list_recordings" });
    expect(list.isError).toBeFalsy();
    const r = await client.callTool({ name: "get_recording", arguments: {} });
    expect(r.isError).toBeFalsy();
    expect(images(r)).toHaveLength(4);
    await Bun.sleep(20); // let the queued status writes fail
    expect(err).toHaveBeenCalledWith(expect.stringContaining("EACCES"));
  } finally {
    err.mockRestore();
    await chmod(dir, 0o700);
  }
});

test("remove deletes the status file", async () => {
  const { dir, status } = await statusSetup();
  status.remove();
  expect(await readFile(join(dir, "4242.json"), "utf8").catch(() => "gone")).toBe("gone");
});
