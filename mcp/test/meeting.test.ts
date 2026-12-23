// Meetings (036): list_meetings, get_meeting, and the recording tools skipping meetings.
import { expect, test } from "bun:test";
import { cp, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { type AgentStatus, createServer, MAX_FRAMES } from "../src/server";

const FIXTURES = join(import.meta.dir, "../../schema/fixtures");
const REC = "01JEB5R2X0Q8M4N7T9V3W6Y1ZK";
const GUIDE = "01JEB7A3K5M2P8R4T6V9W1X3YZ";
const MEET = "01JEMX7Q2B4C6D8E9F0G1H2J3K"; // newest of the fixtures
const AUDIO = "01JEMX7Q2B4C6D8E9F0G1H2J3M"; // an Audio only copy, newer still

/** The sample meeting, recording and guide; with `audio`, also a newer Audio only meeting without systemApp. */
async function library({ audio = false } = {}) {
  const root = await mkdtemp(join(tmpdir(), "recorder-"));
  await cp(join(FIXTURES, "sample-meeting"), join(root, MEET), { recursive: true });
  await cp(join(FIXTURES, "sample-recording"), join(root, REC), { recursive: true });
  await cp(join(FIXTURES, "sample-guide"), join(root, GUIDE), { recursive: true });
  if (audio) {
    const dir = join(root, AUDIO);
    await cp(join(FIXTURES, "sample-meeting"), dir, { recursive: true });
    await rm(join(dir, "frames"), { recursive: true });
    await rm(join(dir, "frames.json"));
    await rm(join(dir, "video.mp4"));
    await editManifest(root, AUDIO, (m) => {
      delete m.audio.systemApp;
      return { ...m, id: AUDIO, title: "Audio only call", capture: { mode: "none", displayScale: 2 }, counts: { ...m.counts, frames: 0 } };
    });
  }
  return root;
}

const editManifest = async (root: string, id: string, f: (m: any) => any) => {
  const file = join(root, id, "manifest.json");
  await writeFile(file, JSON.stringify(f(JSON.parse(await readFile(file, "utf8")))));
};

const noStatus = { write: async () => {}, read: async () => {}, remove: () => {}, file: "" } as unknown as AgentStatus;
async function call(root: string, name: string, args: Record<string, unknown> = {}, status = noStatus): Promise<any> {
  const [a, b] = InMemoryTransport.createLinkedPair();
  await createServer(root, status).connect(a);
  const client = new Client({ name: "test", version: "0" });
  await client.connect(b);
  return client.callTool({ name, arguments: args });
}
const texts = (r: any) => r.content.filter((c: any) => c.type === "text").map((c: any) => c.text as string);
const images = (r: any) => r.content.filter((c: any) => c.type === "image");

test("list_meetings: empty", async () => {
  const root = await mkdtemp(join(tmpdir(), "recorder-"));
  await cp(join(FIXTURES, "sample-recording"), join(root, REC), { recursive: true });
  expect(texts(await call(root, "list_meetings"))).toEqual(["No meetings yet. Record one with Recorder (Meeting in the capture bar)."]);
});

test("list_meetings: only meetings, newest first, with what was shared", async () => {
  expect(texts(await call(await library({ audio: true }), "list_meetings"))[0]!.split("\n")).toEqual([
    `${AUDIO}  2026-12-08T10:00:00Z  01:02  audio only  ~1857 tokens  Audio only call`,
    `${MEET}  2026-12-08T10:00:00Z  01:02  window  ~1857 tokens  Thanks for joining. Can you share the sign-up page?`,
  ]);
});

test("get_meeting without id: header with speakers, named transcript (an unnamed voice of one app reads its name, B-045), scene frames, estimate", async () => {
  const r = await call(await library(), "get_meeting");
  expect(r.isError).toBeFalsy();
  const [head, ...labels] = texts(r);
  const lines = head.split("\n");
  expect(lines.slice(0, 5)).toEqual([
    "🤖 Recorder meeting · “Thanks for joining. Can you share the sign-up page?”",
    "0:01:02 · window · Me + 2 others (Zoom) · 3 frames · voice in en",
    `id ${MEET}, recorded 2026-12-08T10:00:00Z`,
    "Hidden on purpose: 1 phone number. Blurred or covered areas and [placeholders] are not bugs.",
    "Speakers: Me, Anna, Zoom 2",
  ]);
  expect(lines).toContain("[0:01] Anna: Thanks for joining. Can you share the sign-up page?");
  expect(lines).toContain("[0:11] Zoom 2: When the password is too short it just says undefined under the button.");
  expect(lines).toContain("[0:05] Me: Sure, sharing the Safari window now. This is the form from the last release.");
  expect(labels).toEqual(["Frame 0001 at 00:00.0 (interval)", "Frame 0002 at 00:21.4 (scene)", "Frame 0003 at 00:44.8 (scene)"]);
  expect(images(r)).toHaveLength(3);
  const chars = texts(r).join("").length - lines.at(-1)!.length - 2; // the estimate counts the text without itself
  expect(lines.at(-1)).toBe(`About ${Math.round((3 * 760 * 560) / 750 + chars / 4)} tokens in this result (estimate).`);
});

test("get_meeting by id; a segment without speaker reads ?, any other string as is", async () => {
  const root = await library({ audio: true });
  const file = join(root, MEET, "transcript.json");
  const t = JSON.parse(await readFile(file, "utf8"));
  delete t[0].speaker;
  t[1].speaker = "Dana";
  await writeFile(file, JSON.stringify(t));
  const head = texts(await call(root, "get_meeting", { id: MEET }))[0]!;
  expect(head).toContain("\n[0:01] ?: Thanks for joining.");
  expect(head).toContain("\n[0:05] Dana: Sure, sharing");
});

/** The sample meeting as it was before 044: no speakers, Others lines, never checked for sensitive data (047). */
async function oldMeeting(root: string) {
  await editManifest(root, MEET, (m) => (delete m.speakers, delete m.redactions, m));
  const file = join(root, MEET, "transcript.json");
  const t = JSON.parse(await readFile(file, "utf8"));
  await writeFile(file, JSON.stringify(t.map((s: any) => ({ ...s, speaker: s.speaker === "me" ? "me" : "others" }))));
}

test("get_meeting on a meeting from before 044: Me + Others, no Speakers line, others lines read the app's name (B-045)", async () => {
  const root = await library();
  await oldMeeting(root);
  const lines = texts(await call(root, "get_meeting"))[0]!.split("\n");
  expect(lines.slice(0, 4)).toEqual([
    "🤖 Recorder meeting · “Thanks for joining. Can you share the sign-up page?”",
    "0:01:02 · window · Me + Others (Zoom) · 3 frames · voice in en",
    `id ${MEET}, recorded 2026-12-08T10:00:00Z`,
    "Me is the user's microphone; Others is the system audio (the other people on the call). Times are from the start.",
  ]);
  expect(lines).toContain("[0:01] Zoom: Thanks for joining. Can you share the sign-up page?");
  expect(lines.some((l: string) => l.startsWith("Speakers:"))).toBe(false);
});

test("get_meeting with all apps' sound (no systemApp): Others and Speaker n as before (B-045)", async () => {
  const root = await library();
  await editManifest(root, MEET, (m) => (delete m.audio.systemApp, m));
  let lines = texts(await call(root, "get_meeting"))[0]!.split("\n");
  expect(lines[4]).toBe("Speakers: Me, Anna, Speaker 2");
  await oldMeeting(root);
  lines = texts(await call(root, "get_meeting"))[0]!.split("\n");
  expect(lines).toContain("[0:01] Others: Thanks for joining. Can you share the sign-up page?");
});

test("get_meeting: one other voice, an empty name reads the app's name alone (B-045), nobody else reads Me only", async () => {
  const root = await library();
  await editManifest(root, MEET, (m) => ({ ...m, speakers: [{ id: "s1", name: "  ", talkSec: 31.2 }] }));
  let lines = texts(await call(root, "get_meeting"))[0]!.split("\n");
  expect(lines[1]).toBe("0:01:02 · window · Me + 1 other (Zoom) · 3 frames · voice in en");
  expect(lines[4]).toBe("Speakers: Me, Zoom");
  expect(lines).toContain("[0:01] Zoom: Thanks for joining. Can you share the sign-up page?");
  await editManifest(root, MEET, (m) => ({ ...m, speakers: [] }));
  lines = texts(await call(root, "get_meeting"))[0]!.split("\n");
  expect(lines[1]).toBe("0:01:02 · window · Me only (Zoom) · 3 frames · voice in en");
  expect(lines[4]).toBe("Speakers: Me");
});

test("get_meeting: Audio only and all apps' sound, no frames", async () => {
  const r = await call(await library({ audio: true }), "get_meeting");
  const head = texts(r)[0]!;
  expect(head.split("\n")[1]).toBe("0:01:02 · audio only · Me + 2 others · no frames · voice in en");
  expect(head).toContain("None: nothing was shared (audio only).");
  expect(images(r)).toHaveLength(0);
  expect(texts(r)).toHaveLength(1);
  expect(head).toMatch(/\n\nAbout \d+ tokens in this result \(estimate\)\.$/);
});

test("get_meeting caps frames at 20", async () => {
  const root = await library();
  const frames = Array.from({ length: 45 }, (_, i) => ({ file: "frames/0002.jpg", t: i + 1, reason: "scene" }));
  await writeFile(join(root, MEET, "frames.json"), JSON.stringify(frames));
  const r = await call(root, "get_meeting", { id: MEET });
  expect(images(r)).toHaveLength(MAX_FRAMES);
  expect(texts(r)[0]!.split("\n")[1]).toContain(`${MAX_FRAMES} of 45 frames`);
});

async function errorOf(root: string, id?: string) {
  const r = await call(root, "get_meeting", id ? { id } : {});
  expect(r.isError).toBe(true);
  expect(r.content).toHaveLength(1);
  return texts(r)[0]!.split("\n");
}
const E = "🤖 Recorder · couldn't load the meeting: ";
const useList = "Use an id from list_meetings.";

test("get_meeting errors", async () => {
  const root = await library();
  expect(await errorOf(await mkdtemp(join(tmpdir(), "recorder-")))).toEqual([`${E}no meetings yet`, "Record one with Recorder (Meeting in the capture bar)."]);
  expect(await errorOf(root, "../x")).toEqual([`${E}“../x” isn't a meeting id`, useList]);
  expect(await errorOf(root, AUDIO)).toEqual([`${E}no meeting with id ${AUDIO}`, useList]);
  expect(await errorOf(root, REC)).toEqual([`${E}${REC} is a recording, not a meeting`, useList]);
  expect(await errorOf(root, GUIDE)).toEqual([`${E}${GUIDE} is a guide, not a meeting`, useList]);
  await rm(join(root, MEET, "frames/0002.jpg"));
  expect(await errorOf(root, MEET)).toEqual([`${E}the package is damaged (frames/0002.jpg)`, "Record it again, or pick another."]);
  await editManifest(root, MEET, (m) => ({ ...m, status: "processing" }));
  expect(await errorOf(root, MEET)).toEqual([`${E}it is still processing`, "Wait for Recorder to finish, or pick another."]);
  await editManifest(root, MEET, (m) => ({ ...m, schemaVersion: 2 }));
  expect(await errorOf(root)).toEqual([`${E}it uses package format v2, this server reads v1`, "Update Recorder."]);
});

test("get_meeting writes the agent side channel like get_recording", async () => {
  const calls: unknown[] = [];
  const status = { ...noStatus, write: async (p: unknown) => void calls.push(["write", p]), read: async (id: string, n: number) => void calls.push(["read", id, n]) };
  await call(await library(), "get_meeting", {}, status as unknown as AgentStatus);
  expect(calls.slice(-3)).toEqual([["write", { reading: MEET }], ["read", MEET, 3], ["write", { reading: null }]]);
});

test("recording tools skip and reject meetings", async () => {
  const root = await library();
  expect(texts(await call(root, "list_recordings"))[0]).not.toContain(MEET);
  expect(texts(await call(root, "get_recording"))[0]).toContain(`id ${REC}`);
  const get = await call(root, "get_recording", { id: MEET });
  expect(get.isError).toBe(true);
  expect(texts(get)[0]).toBe(`🤖 Recorder · couldn't load the recording: ${MEET} is a meeting, not a recording\nUse an id from list_recordings.`);
  const mark = await call(root, "mark_recording_done", { id: MEET, marks: [1] });
  expect(mark.isError).toBe(true);
  expect(texts(mark)[0]).toBe(`🤖 Recorder · couldn't mark the recording: ${MEET} is a meeting, not a recording\nUse an id from list_recordings.`);
});
