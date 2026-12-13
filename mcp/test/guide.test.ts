// Guides (014): list_guides, get_guide, mark_guide_done, and recordings tools skipping guides.
import { expect, test } from "bun:test";
import { cp, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { createServer, guideHeader } from "../src/server";

const FIXTURES = join(import.meta.dir, "../../schema/fixtures");
const REC = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";
const GUIDE = "01JEB7A3K5M2P8R4T6V9W1X3YZ";
const NEWER_GUIDE = "01M93Q3JZY3Z971N6JFJS90DC6";

/** A library with the sample recording and the sample guide; `extra` adds more copies of the guide. */
async function library(extra: Record<string, Record<string, unknown>> = {}) {
  const root = await mkdtemp(join(tmpdir(), "recorder-"));
  await cp(join(FIXTURES, "sample-recording"), join(root, REC), { recursive: true });
  for (const [id, manifest] of [[GUIDE, {}], ...Object.entries(extra)] as const) {
    const dir = join(root, id);
    await cp(join(FIXTURES, "sample-guide"), dir, { recursive: true });
    const m = JSON.parse(await readFile(join(dir, "manifest.json"), "utf8"));
    await writeFile(join(dir, "manifest.json"), JSON.stringify({ ...m, id: id.replace(/^\.|\.partial$/g, ""), ...manifest }));
  }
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
const progress = async (root: string, id = GUIDE) => JSON.parse(await readFile(join(root, id, "progress.json"), "utf8"));

test("list_guides lists ready guides newest first with progress, skipping recordings and unfinished ones", async () => {
  const root = await library({
    [NEWER_GUIDE]: { title: "Newer guide" },
    ".01M93Q3JZY3Z971N6JFJS90DC7.partial": {},
    "01M93Q3JZY3Z971N6JFJS90DC8": { status: "processing" },
  });
  await rm(join(root, NEWER_GUIDE, "progress.json"));
  const [text] = texts(await call(root, "list_guides"));
  expect(text.split("\n")).toEqual([
    `${NEWER_GUIDE}  2026-12-05T15:40:00Z  2 marks  0 of 2 done  Newer guide`,
    `${GUIDE}  2026-12-05T15:40:00Z  2 marks  1 of 2 done  Make the Create account button blue`,
  ]);
});

test("list_guides with no guides says so", async () => {
  const root = await library();
  await rm(join(root, GUIDE), { recursive: true });
  expect(texts(await call(root, "list_guides"))[0]).toBe("No guides yet. Make one with Recorder.");
});

test("get_guide without id returns the latest guide, every mark and its still", async () => {
  const root = await library({ [NEWER_GUIDE]: { title: "Newer guide" } });
  const r = await call(root, "get_guide");
  const [head, ...labels] = texts(r);
  expect(head.split("\n").slice(0, 3)).toEqual([
    "🤖 Recorder guide · “Newer guide”",
    "2 marks · 1 of 2 done",
    `Guide ${NEWER_GUIDE}, made 2026-12-05T15:40:00Z`,
  ]);
  expect(head.split("\n").some((l: string) => l.startsWith("# "))).toBe(false);
  expect(head).toContain("Target: window of Safari, 760×560 pt; each still shows the whole target as 760×560 px (1.000 px per pt).");
  expect(head).toContain("All 2 marks follow.");
  expect(head).toContain("## Mark 1: done (by claude, 2026-12-05T15:52:10Z)");
  expect(head).toContain("At 00:02.1, click at (380, 310) on button “Create account”");
  expect(head).toContain("Fix: Make the Create account button blue.\nTyped: “Same blue as Sign in”\nSaid:");
  expect(head).toContain("## Mark 2: not done");
  expect(head).toContain("At 00:06.4, drawing around (210, 384) → (410, 420)");
  expect(head).toContain("Said: “This should say password must be at least 8 characters, under the password field.”");
  expect(labels).toEqual(["Mark 1 still (click at 00:02.1)", "Mark 2 still (drawing at 00:06.4)"]);
  const jpeg = await readFile(join(FIXTURES, "sample-guide/stills/1.jpg"));
  expect(images(r)[0]).toEqual({ type: "image", data: jpeg.toString("base64"), mimeType: "image/jpeg" });
});

test("get_guide by id with chosen marks shows only those", async () => {
  const root = await library({ [NEWER_GUIDE]: {} });
  const r = await call(root, "get_guide", { id: GUIDE, marks: [2] });
  const [head, ...labels] = texts(r);
  expect(head).toContain(`Guide ${GUIDE}`);
  expect(head).toContain("Showing mark 2 of 2.");
  expect(head).not.toContain("## Mark 1");
  expect(labels).toEqual(["Mark 2 still (drawing at 00:06.4)"]);
  expect(images(r)).toHaveLength(1);
});

test("get_guide falls back to typed, then said, for the fix", async () => {
  const root = await library();
  const file = join(root, GUIDE, "guide.json");
  const g = JSON.parse(await readFile(file, "utf8"));
  g.marks[0] = { ...g.marks[0], type: "label", typed: "Blue, please", fix: undefined };
  delete g.marks[1].fix;
  await writeFile(file, JSON.stringify(g));
  const [head] = texts(await call(root, "get_guide"));
  expect(head).toContain("Fix: Blue, please\nTyped: “Blue, please”");
  expect(head).toContain("Fix: This should say password must be at least 8 characters, under the password field.");
});

test("guideHeader: messy title on one line, singular mark", () => {
  const g = {
    manifest: { title: "  Fix the\n“login”\r\n page " },
    guide: { marks: [{ n: 1 }] },
    progress: { marks: {} },
  } as any;
  expect(guideHeader(g)).toBe("🤖 Recorder guide · “Fix the “login” page”\n1 mark · 0 of 1 done");
});

/** Every get_guide failure: isError and exactly the two lines. */
async function expectError(r: any, reason: string, todo: string) {
  expect(r.isError).toBe(true);
  expect(texts(r)).toEqual([`🤖 Recorder · couldn't load the guide: ${reason}\n${todo}`]);
}

test("get_guide errors are two-line tool errors", async () => {
  const root = await library({ "01M93Q3JZY3Z971N6JFJS90DC8": { status: "processing" } });
  const useList = "Use an id from list_guides.";
  await expectError(await call(root, "get_guide", { id: "../x" }), "“../x” isn't a guide id", useList);
  await expectError(await call(root, "get_guide", { id: NEWER_GUIDE }), `no guide with id ${NEWER_GUIDE}`, useList);
  await expectError(await call(root, "get_guide", { id: REC }), `${REC} is a recording, not a guide`, useList);
  await expectError(
    await call(root, "get_guide", { id: "01M93Q3JZY3Z971N6JFJS90DC8" }),
    "it is still processing",
    "Wait for Recorder to finish, or pick another.",
  );
  await expectError(
    await call(root, "get_guide", { id: GUIDE, marks: [2, 5] }),
    `guide ${GUIDE} has no mark 5; it has marks 1–2`,
    "Pick marks from 1 to 2.",
  );
  await expectError(await call(await mkdtemp(join(tmpdir(), "recorder-")), "get_guide"), "no guides yet", "Make one with Recorder.");
  await rm(join(root, GUIDE, "stills/1.jpg"));
  await expectError(await call(root, "get_guide", { id: GUIDE }), "the package is damaged (stills/1.jpg)", "Record it again, or pick another.");
});

test("a newer schema version asks to update Recorder", async () => {
  const root = await library({ [NEWER_GUIDE]: { schemaVersion: 2 } });
  for (const r of [await call(root, "get_guide"), await call(root, "get_guide", { id: NEWER_GUIDE }), await call(root, "list_guides")]) {
    expect(r.isError).toBe(true);
    expect(texts(r)[0]).toContain("Update Recorder");
  }
});

test("mark_guide_done writes progress.json, merging with existing entries, and nothing else", async () => {
  const root = await library();
  const files = async () => (await readdir(join(root, GUIDE), { recursive: true })).sort(); // recursive order isn't stable
  const before = await files();
  const r = await call(root, "mark_guide_done", { id: GUIDE, marks: [2] });
  expect(texts(r)[0]).toBe(`Guide ${GUIDE}: mark 2 done. 2 of 2 done.`);
  const p = await progress(root);
  expect(p.marks["1"]).toEqual({ done: true, by: "claude", at: "2026-12-05T15:52:10Z" });
  expect(p.marks["2"]).toMatchObject({ done: true, by: "claude" });
  expect(p.marks["2"].at).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  expect(await files()).toEqual(before); // no temp file left, nothing added
  const g = await readFile(join(root, GUIDE, "guide.json"), "utf8");
  expect(g).toBe(await readFile(join(FIXTURES, "sample-guide/guide.json"), "utf8"));
});

test("mark_guide_done can mark not done, and creates progress.json when missing", async () => {
  const root = await library();
  await rm(join(root, GUIDE, "progress.json"));
  await call(root, "mark_guide_done", { id: GUIDE, marks: [1, 2] });
  const r = await call(root, "mark_guide_done", { id: GUIDE, marks: [1], done: false });
  expect(texts(r)[0]).toBe(`Guide ${GUIDE}: mark 1 not done. 1 of 2 done.`);
  const p = await progress(root);
  expect([p.marks["1"].done, p.marks["2"].done]).toEqual([false, true]);
});

test("mark_guide_done refuses recordings, partial and unfinished packages, bad ids and unknown marks", async () => {
  const root = await library({ "01M93Q3JZY3Z971N6JFJS90DC8": { status: "processing" } });
  const cases: [Record<string, unknown>, string][] = [
    [{ id: REC, marks: [1] }, "is a recording, not a guide"],
    [{ id: ".01M93Q3JZY3Z971N6JFJS90DC7.partial", marks: [1] }, "isn't a guide id"],
    [{ id: "01M93Q3JZY3Z971N6JFJS90DC8", marks: [1] }, "it is still processing"],
    [{ id: "../../etc", marks: [1] }, "isn't a guide id"],
    [{ id: GUIDE, marks: [3] }, "has no mark 3"],
  ];
  for (const [args, message] of cases) {
    const r = await call(root, "mark_guide_done", args);
    expect(r.isError).toBe(true);
    expect(texts(r)[0]).toContain(message);
  }
  expect(await readFile(join(root, REC, "progress.json"), "utf8").catch(() => "none")).toBe("none");
  expect((await progress(root)).marks["3"]).toBeUndefined();
});

test("list_recordings and get_recording skip guides", async () => {
  const root = await library({ [NEWER_GUIDE]: {} }); // guides newer than the recording
  const [list] = texts(await call(root, "list_recordings"));
  expect(list.split("\n")).toHaveLength(1);
  expect(list).toStartWith(REC);
  expect(texts(await call(root, "get_recording"))[0]).toContain(`id ${REC}`);
  const r = await call(root, "get_recording", { id: GUIDE });
  expect(r.isError).toBe(true);
  expect(texts(r)[0]).toContain("is a guide, not a recording");
});
