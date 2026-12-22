// Hidden sensitive data (047): the "Hidden on purpose" line, and no silent older item while the newest is being made secure.
import { describe, expect, test } from "bun:test";
import { cp, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { type AgentStatus, createServer } from "../src/server";

const FIXTURES = join(import.meta.dir, "../../schema/fixtures");
const id = (n: number) => `01JEMX7Q2B4C6D8E9F0G1H2J0${n}`; // sorts by n
type Kind = "recording" | "meeting";

const emptyRoot = () => mkdtemp(join(tmpdir(), "recorder-"));

/** Adds the kind's fixture as `folder`, with manifest fields overridden; undefined removes a field. */
async function add(root: string, kind: Kind, folder: string, manifest: object = {}) {
  const dir = join(root, folder);
  await cp(join(FIXTURES, `sample-${kind}`), dir, { recursive: true });
  const file = join(dir, "manifest.json");
  await writeFile(file, JSON.stringify({ ...JSON.parse(await readFile(file, "utf8")), id: folder, ...manifest }));
}

const noStatus = { write: async () => {}, read: async () => {}, remove: () => {}, file: "" } as unknown as AgentStatus;
async function call(root: string, name: string, args: Record<string, unknown> = {}): Promise<{ isError: boolean; lines: string[] }> {
  const [a, b] = InMemoryTransport.createLinkedPair();
  await createServer(root, noStatus).connect(a);
  const client = new Client({ name: "test", version: "0" });
  await client.connect(b);
  const r: any = await client.callTool({ name, arguments: args });
  return { isError: !!r.isError, lines: r.content[0].text.split("\n") };
}

const HIDDEN = "Hidden on purpose: ";
const NOTE = ". Blurred or covered areas and [placeholders] are not bugs.";

describe.each(["recording", "meeting"] as const)("%s", (kind) => {
  const get = `get_${kind}`;

  /** The lines of a ready item with these `redactions`. */
  async function linesWith(redactions: unknown) {
    const root = await emptyRoot();
    await add(root, kind, id(1), { redactions });
    const r = await call(root, get);
    expect(r.isError).toBe(false);
    expect(r.lines[2]).toStartWith(`id ${id(1)}, recorded `);
    return r.lines;
  }
  const hasNoLine = (lines: string[]) => expect(lines.filter((l) => l.startsWith("Hidden"))).toEqual([]);

  test("no line when redactions is missing or []", async () => {
    hasNoLine(await linesWith(undefined));
    hasNoLine(await linesWith([]));
  });

  test("one line after the id line: singular, plural and the table's order", async () => {
    expect((await linesWith([{ type: "email", count: 1 }]))[3]).toBe(`${HIDDEN}1 email${NOTE}`);
    const lines = await linesWith([{ type: "email", count: 1 }, { type: "key", count: 4 }]);
    expect(lines[3]).toBe(`${HIDDEN}4 api keys, 1 email${NOTE}`);
    expect(lines.filter((l) => l.startsWith("Hidden"))).toHaveLength(1);
  });

  test("every type has its words, one and several", async () => {
    const types = ["key", "env", "password", "email", "phone", "card", "custom", "area"];
    const line = async (count: number) => (await linesWith(types.map((type) => ({ type, count }))))[3];
    expect(await line(1)).toBe(
      `${HIDDEN}1 api key, 1 secret, 1 password, 1 email, 1 phone number, 1 card number, 1 custom match, 1 drawn area${NOTE}`,
    );
    expect(await line(2)).toBe(
      `${HIDDEN}2 api keys, 2 secrets, 2 passwords, 2 emails, 2 phone numbers, 2 card numbers, 2 custom matches, 2 drawn areas${NOTE}`,
    );
  });

  test("unknown types and malformed entries are skipped, the rest still shows and the item still loads", async () => {
    const lines = await linesWith([{ type: "face", count: 2 }, { type: "phone", count: 3 }, { type: "key" }, { type: "env", count: 0 }, null, "card"]);
    expect(lines[3]).toBe(`${HIDDEN}3 phone numbers${NOTE}`);
    hasNoLine(await linesWith([{ type: "face", count: 2 }]));
    hasNoLine(await linesWith({ key: 1 }));
    hasNoLine(await linesWith(null));
  });

  const refused = [
    `🤖 Recorder · couldn't load the ${kind}: the newest one is being made secure`,
    "Finish or cancel it in Recorder, then run this again. For an older one, pass its id.",
  ];
  const processing = { status: "processing" };

  test("without id: refused while the newest one is being made secure, and lists leave it out", async () => {
    const root = await emptyRoot();
    await add(root, kind, id(1));
    await add(root, kind, id(2), processing);
    expect(await call(root, get)).toEqual({ isError: true, lines: refused });
    const list = (await call(root, `list_${kind}s`)).lines;
    expect(list).toHaveLength(1);
    expect(list[0]).toStartWith(id(1));
  });

  test("without id: refused when none is ready", async () => {
    const root = await emptyRoot();
    await add(root, kind, id(1), processing);
    expect(await call(root, get)).toEqual({ isError: true, lines: refused });
  });

  test("without id: a failed newer one doesn't hide the one being made secure", async () => {
    const root = await emptyRoot();
    await add(root, kind, id(1));
    await add(root, kind, id(2), processing);
    await add(root, kind, id(3), { status: "failed" });
    expect((await call(root, get)).lines).toEqual(refused);
  });

  test("without id: an older one being made secure, and newer failed, .partial, broken or other-kind folders, change nothing", async () => {
    const root = await emptyRoot();
    await add(root, kind, id(1), processing);
    await add(root, kind, id(2));
    await add(root, kind, id(3), { status: "failed" });
    await add(root, kind, `.${id(4)}.partial`, { ...processing, id: id(4) });
    await add(root, kind, id(5), { ...processing, title: "" });
    await add(root, kind === "meeting" ? "recording" : "meeting", id(6), processing);
    const r = await call(root, get);
    expect(r.isError).toBe(false);
    expect(r.lines[2]).toStartWith(`id ${id(2)}, `);
  });

  test("with an id: the one being made secure is still processing, an older one loads", async () => {
    const root = await emptyRoot();
    await add(root, kind, id(1));
    await add(root, kind, id(2), processing);
    expect((await call(root, get, { id: id(2) })).lines).toEqual([
      `🤖 Recorder · couldn't load the ${kind}: it is still processing`,
      "Wait for Recorder to finish, or pick another.",
    ]);
    const older = await call(root, get, { id: id(1) });
    expect(older.isError).toBe(false);
    expect(older.lines[2]).toStartWith(`id ${id(1)}, `);
  });
});

test("get_meeting: the line comes before Speakers; the fixture's placeholder is in the transcript", async () => {
  const root = await emptyRoot();
  await add(root, "meeting", id(1));
  const { lines } = await call(root, "get_meeting");
  expect(lines[3]).toBe(`${HIDDEN}1 phone number${NOTE}`);
  expect(lines[4]).toBe("Speakers: Me, Anna, Zoom 2");
  expect(lines).toContain("[0:57] Anna: Great, thanks. Let's check again next week, or call me on [phone].");
});
