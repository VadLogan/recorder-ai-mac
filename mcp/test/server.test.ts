import { expect, test } from "bun:test";
import { cp, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { MAX_FRAMES, createServer, pickEvenly } from "../src/server";

const FIXTURE = join(import.meta.dir, "../../schema/fixtures/sample-recording");
const ID = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";

async function connect(root: string) {
  const [a, b] = InMemoryTransport.createLinkedPair();
  await createServer(root).connect(a);
  const client = new Client({ name: "test", version: "0" });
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

test("tools are listed as read-only", async () => {
  const { tools } = await (await connect(await rootWithFixture())).listTools();
  expect(tools.map((t) => t.name).sort()).toEqual(["get_recording", "list_recordings"]);
  expect(tools.every((t) => t.annotations?.readOnlyHint)).toBe(true);
});

test("list_recordings shows the fixture", async () => {
  const r = await (await connect(await rootWithFixture())).callTool({ name: "list_recordings" });
  expect(texts(r)[0]).toContain(`${ID}  2026-12-05T14:12:00Z  00:24.0  ~2331 tokens  The sign-up form`);
});

test("get_recording without id returns the latest with transcript, clicks and all frames", async () => {
  const root = await rootWithFixture();
  const r = await (await connect(root)).callTool({ name: "get_recording", arguments: {} });
  const [head, ...labels] = texts(r);
  expect(head).toContain("# The sign-up form shows undefined instead of an error");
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

test("get_recording errors are tool errors", async () => {
  const client = await connect(await mkdtemp(join(tmpdir(), "recorder-")));
  const none = await client.callTool({ name: "get_recording", arguments: {} });
  expect(none.isError).toBe(true);
  const bad = await client.callTool({ name: "get_recording", arguments: { id: "../x" } });
  expect(bad.isError).toBe(true);
  expect(texts(bad)[0]).toContain("Not a recording id");
});
