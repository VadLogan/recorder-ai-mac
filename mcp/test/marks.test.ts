// Recording marks (032): get_recording's Marks section, mark_recording_done, list_recordings progress; guides only told apart.
import { expect, test } from "bun:test";
import { cp, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { createServer } from "../src/server";

const FIXTURES = join(import.meta.dir, "../../schema/fixtures");
const REC = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";
const PLAIN = "01JEB5R2X0Q8M4N7T9V3W6Y1ZM"; // same recording without marks, newer
const GUIDE = "01JEB7A3K5M2P8R4T6V9W1X3YZ"; // an old guide package, newest

/** The sample recording; with `plain`, also a newer copy without marks; with `guide`, the old sample guide too. */
async function library({ plain = false, guide = false } = {}) {
  const root = await mkdtemp(join(tmpdir(), "recorder-"));
  await cp(join(FIXTURES, "sample-recording"), join(root, REC), { recursive: true });
  if (plain) {
    const dir = join(root, PLAIN);
    await cp(join(FIXTURES, "sample-recording"), dir, { recursive: true });
    for (const name of ["marks.json", "progress.json", "stills", "strokes"]) await rm(join(dir, name), { recursive: true });
    const m = JSON.parse(await readFile(join(dir, "manifest.json"), "utf8"));
    delete m.counts.marks;
    await writeFile(join(dir, "manifest.json"), JSON.stringify({ ...m, id: PLAIN, title: "Plain" }));
  }
  if (guide) await cp(join(FIXTURES, "sample-guide"), join(root, GUIDE), { recursive: true });
  return root;
}

async function connect(root: string) {
  const [a, b] = InMemoryTransport.createLinkedPair();
  await createServer(root, { write: async () => {}, read: async () => {}, remove: () => {}, file: "" } as any).connect(a);
  const client = new Client({ name: "test", version: "0" });
  await client.connect(b);
  return client;
}

const call = async (root: string, name: string, args: Record<string, unknown> = {}) =>
  (await connect(root)).callTool({ name, arguments: args }) as Promise<any>;
const texts = (r: any) => r.content.filter((c: any) => c.type === "text").map((c: any) => c.text as string);
const images = (r: any) => r.content.filter((c: any) => c.type === "image");
const progress = async (root: string, id = REC) => JSON.parse(await readFile(join(root, id, "progress.json"), "utf8"));

test("guide tools are gone; only mark_recording_done writes", async () => {
  const { tools } = await (await connect(await library())).listTools();
  expect(tools.map((t) => t.name).sort()).toEqual(["get_meeting", "get_recording", "list_meetings", "list_recordings", "mark_recording_done"]);
  expect(tools.filter((t) => !t.annotations?.readOnlyHint).map((t) => t.name)).toEqual(["mark_recording_done"]);
});

test("get_recording lists every mark after the clicks, then each still after the frames", async () => {
  const r = await call(await library(), "get_recording", { id: REC });
  const [head, ...labels] = texts(r);
  expect(head.split("\n")[1]).toBe("0:24 · 4 frames · 2 clicks · voice in en · 1 of 3 marks done");
  expect(head.indexOf("## Marks")).toBeGreaterThan(head.indexOf("## Clicks"));
  expect(head.indexOf("## Marks")).toBeLessThan(head.indexOf("## Key frames"));
  expect(head).toContain("All 3 marks follow.");
  // B-046: stills also carry earlier drawings, fainter (B-043); the agent must not take them for the mark.
  expect(head).toContain("fainter strokes are earlier drawings");
  expect(head).toContain(
    [
      "Mark 1 (click) at 00:08.9: done by claude, 2026-12-05T14:30:10Z",
      "Where: at (380, 310) on button “Create account”",
      "Fix: Right here, under the button, it just says undefined.",
      "Said: “Right here, under the button, it just says undefined.”",
    ].join("\n"),
  );
  expect(head).toContain(
    [
      "Mark 2 (drawing) at 00:15.6: to do",
      "Where: around (210, 384) → (410, 420)",
      "Fix: Show \"Password must be at least 8 characters\" under the password field.",
      "Said: “It should say password must be at least 8 characters under the password field.”",
      "Typed: “Show \"Password must be at least 8 characters\" under the password field.”",
    ].join("\n"),
  );
  expect(head).toContain(
    ["Mark 3 (drawing) at 00:23.0: to do", "Where: around (205, 140) → (360, 190)", "Fix: (none yet: see the still)", "", "## Key frames"].join("\n"),
  );
  expect(labels.slice(-3)).toEqual(["Still for mark 1", "Still for mark 2", "Still for mark 3"]);
  expect(images(r)).toHaveLength(7);
  const still = await readFile(join(FIXTURES, "sample-recording/stills/2.jpg"));
  expect(images(r)[5]).toEqual({ type: "image", data: still.toString("base64"), mimeType: "image/jpeg" });
});

test("get_recording with chosen marks shows only those, and all frames", async () => {
  const r = await call(await library(), "get_recording", { marks: [2] });
  const [head, ...labels] = texts(r);
  expect(head).toContain("Showing mark 2 of 3.");
  expect(head).not.toContain("Mark 1 (click)");
  expect(labels.filter((l: string) => l.startsWith("Still"))).toEqual(["Still for mark 2"]);
  expect(images(r)).toHaveLength(5);
});

test("a user tick reads done by user", async () => {
  const root = await library();
  await writeFile(join(root, REC, "progress.json"), JSON.stringify({ marks: { "2": { done: true, by: "user", at: "2026-12-05T14:40:00Z" } } }));
  const [head] = texts(await call(root, "get_recording"));
  expect(head).toContain("Mark 2 (drawing) at 00:15.6: done by user\n");
  expect(head).toContain("Mark 1 (click) at 00:08.9: to do\n");
});

test("a recording without marks reads as before", async () => {
  const r = await call(await library({ plain: true }), "get_recording", { id: PLAIN });
  const [head] = texts(r);
  expect(head.split("\n")[1]).toBe("0:24 · 4 frames · 2 clicks · voice in en");
  expect(head).not.toContain("## Marks");
  expect(images(r)).toHaveLength(4);
});

/** Two-line tool error. */
function expectError(r: any, lines: [string, string]) {
  expect(r.isError).toBe(true);
  expect(texts(r)).toEqual([lines.join("\n")]);
}
const E = "🤖 Recorder · couldn't load the recording: ";

test("get_recording errors: unknown mark, marks on a recording without marks, a guide id", async () => {
  const root = await library({ plain: true, guide: true });
  expectError(await call(root, "get_recording", { id: REC, marks: [2, 5] }), [
    `${E}recording ${REC} has no mark 5; it has marks 1–3`,
    "Pick marks from 1 to 3.",
  ]);
  expectError(await call(root, "get_recording", { id: PLAIN, marks: [1] }), [
    `${E}recording ${PLAIN} has no marks`,
    "Omit marks to load the whole recording.",
  ]);
  expectError(await call(root, "get_recording", { id: GUIDE }), [`${E}${GUIDE} is a guide, not a recording`, "Use an id from list_recordings."]);
  await rm(join(root, REC, "stills/1.jpg"));
  expectError(await call(root, "get_recording", { id: REC }), [`${E}the package is damaged (stills/1.jpg)`, "Record it again, or pick another."]);
  await writeFile(join(root, REC, "marks.json"), "[{}]");
  expectError(await call(root, "get_recording", { id: REC }), [`${E}the package is damaged (marks.json)`, "Record it again, or pick another."]);
});

test("list_recordings adds marks progress, skips guides", async () => {
  const [text] = texts(await call(await library({ plain: true, guide: true }), "list_recordings"));
  const lines = text.split("\n");
  expect(lines).toHaveLength(2);
  expect(lines[0]).toStartWith(PLAIN);
  expect(lines[0]).not.toContain("marks done");
  expect(lines[1]).toStartWith(REC);
  expect(lines[1]).toEndWith("The sign-up form shows undefined instead of an error · 1 of 3 marks done");
});

test("mark_recording_done writes progress.json, merging with existing entries, and nothing else", async () => {
  const root = await library();
  const files = async () => (await readdir(join(root, REC), { recursive: true })).sort(); // recursive order isn't stable
  const before = await files();
  const r = await call(root, "mark_recording_done", { id: REC, marks: [2] });
  expect(texts(r)[0]).toBe(`Recording ${REC}: mark 2 done. 2 of 3 marks done.`);
  const p = await progress(root);
  expect(p.marks["1"]).toEqual({ done: true, by: "claude", at: "2026-12-05T14:30:10Z" });
  expect(p.marks["2"]).toMatchObject({ done: true, by: "claude" });
  expect(p.marks["2"].at).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  expect(await files()).toEqual(before); // no temp file left, nothing added
  expect(await readFile(join(root, REC, "marks.json"), "utf8")).toBe(await readFile(join(FIXTURES, "sample-recording/marks.json"), "utf8"));
});

test("mark_recording_done can untick, and creates progress.json when missing", async () => {
  const root = await library();
  await rm(join(root, REC, "progress.json"));
  await call(root, "mark_recording_done", { id: REC, marks: [1, 2] });
  const r = await call(root, "mark_recording_done", { id: REC, marks: [1], done: false });
  expect(texts(r)[0]).toBe(`Recording ${REC}: mark 1 not done. 1 of 3 marks done.`);
  const p = await progress(root);
  expect([p.marks["1"].done, p.marks["2"].done]).toEqual([false, true]);
});

test("mark_recording_done refuses no marks, guides, partial and unfinished packages, bad ids and unknown marks", async () => {
  const root = await library({ plain: true, guide: true });
  const guideProgress = await readFile(join(root, GUIDE, "progress.json"), "utf8");
  const cases: [Record<string, unknown>, string][] = [
    [{ id: PLAIN, marks: [1] }, `recording ${PLAIN} has no marks`],
    [{ id: GUIDE, marks: [1] }, "is a guide, not a recording"],
    [{ id: `.${REC}.partial`, marks: [1] }, "isn't a recording id"],
    [{ id: "../../etc", marks: [1] }, "isn't a recording id"],
    [{ id: REC, marks: [4] }, "has no mark 4"],
  ];
  for (const [args, message] of cases) {
    const r = await call(root, "mark_recording_done", args);
    expect(r.isError).toBe(true);
    expect(texts(r)[0]).toStartWith("🤖 Recorder · couldn't mark the recording: ");
    expect(texts(r)[0]).toContain(message);
  }
  const m = JSON.parse(await readFile(join(root, REC, "manifest.json"), "utf8"));
  await writeFile(join(root, REC, "manifest.json"), JSON.stringify({ ...m, status: "processing" }));
  expect(texts(await call(root, "mark_recording_done", { id: REC, marks: [1] }))[0]).toContain("it is still processing");
  expect(await readFile(join(root, PLAIN, "progress.json"), "utf8").catch(() => "none")).toBe("none");
  expect((await progress(root)).marks["3"]).toBeUndefined();
  expect(await readFile(join(root, GUIDE, "progress.json"), "utf8")).toBe(guideProgress);
});
