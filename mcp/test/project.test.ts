import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdir, mkdtemp, realpath, rm, symlink, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { projectFolder } from "../src/project";

// A home folder and repos in a temporary folder, which the function is told isn't one.
let base: string, home: string, repo: string;
const git = (cwd: string, ...args: string[]) => {
  const r = Bun.spawnSync(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", ...args], { cwd });
  if (!r.success) throw new Error(r.stderr.toString());
};
const folder = (dir: string, temporary: string[] = []) => projectFolder({ CLAUDE_PROJECT_DIR: dir }, () => "/nowhere", home, temporary);

beforeAll(async () => {
  base = await realpath(await mkdtemp(join(tmpdir(), "recorder-project-")));
  home = join(base, "home");
  repo = join(home, "work/shop web");
  await mkdir(join(repo, "src/deep"), { recursive: true });
  git(repo, "init", "-q");
  git(repo, "commit", "-q", "--allow-empty", "-m", "first");
});
afterAll(() => rm(base, { recursive: true, force: true }));

test("CLAUDE_PROJECT_DIR comes before the working directory", async () => {
  const other = join(home, "other");
  await mkdir(other);
  expect(projectFolder({ CLAUDE_PROJECT_DIR: repo }, () => other, home, [])).toBe(repo);
  expect(projectFolder({}, () => other, home, [])).toBe(other);
  expect(projectFolder({ CLAUDE_PROJECT_DIR: "" }, () => other, home, [])).toBe(other);
});

test("a folder in a repo becomes the repo's top level, through symlinks too", async () => {
  expect(folder(join(repo, "src/deep"))).toBe(repo);
  await symlink(repo, join(home, "link"));
  expect(folder(join(home, "link/src"))).toBe(repo);
});

test("a worktree becomes its main repo's folder, wherever it is", () => {
  const inside = join(repo, ".claude/worktrees/a"), scratch = join(home, "Library/scratch");
  git(repo, "worktree", "add", "-q", inside);
  git(repo, "worktree", "add", "-q", scratch);
  expect(folder(inside)).toBe(repo);
  expect(folder(scratch)).toBe(repo);
});

test("a bare repo's worktree and a submodule are their own top level", async () => {
  const bare = join(home, "bare.git"), tree = join(home, "tree"), sub = join(repo, "vendor/lib");
  git(home, "clone", "-q", "--bare", repo, bare);
  git(bare, "worktree", "add", "-q", tree);
  expect(folder(tree)).toBe(tree);
  git(repo, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", bare, "vendor/lib");
  expect(folder(sub)).toBe(sub);
});

test("no project for /, home, ~/Library, temporary folders and a missing folder", async () => {
  await mkdir(join(home, "Library/Application Support/Claude/scratch"), { recursive: true });
  const temporary = join(base, "tmp");
  await mkdir(join(temporary, "x"), { recursive: true });
  expect(folder("/")).toBeNull();
  expect(folder(home)).toBeNull();
  expect(folder(join(home, "Library/Application Support/Claude/scratch"))).toBeNull();
  expect(folder(temporary, [temporary])).toBeNull();
  expect(folder(join(temporary, "x"), [temporary])).toBeNull();
  expect(folder(join(home, "gone"))).toBeNull();
  // This Mac's own, with nothing passed in.
  for (const dir of ["/", homedir(), base, "/tmp"]) expect(projectFolder({ CLAUDE_PROJECT_DIR: dir })).toBeNull();
});

test("B-060: a repo at home doesn't hide the folders in it", async () => {
  const dotfiles = join(base, "dotfiles"), at = (dir: string, temporary: string[] = []) =>
    projectFolder({ CLAUDE_PROJECT_DIR: join(dotfiles, dir) }, () => "/nowhere", dotfiles, temporary);
  for (const dir of ["notes/deep", "Library/scratch", "tmp/x", "app/src"]) await mkdir(join(dotfiles, dir), { recursive: true });
  git(dotfiles, "init", "-q");
  git(dotfiles, "commit", "-q", "--allow-empty", "-m", "first");
  git(join(dotfiles, "app"), "init", "-q");
  git(dotfiles, "worktree", "add", "-q", join(dotfiles, "tree"));
  expect(at("notes/deep")).toBe(join(dotfiles, "notes/deep"));
  expect(at("app/src")).toBe(join(dotfiles, "app"));
  expect(at("tree")).toBe(join(dotfiles, "tree"));
  expect(at(".")).toBeNull();
  expect(at("Library/scratch")).toBeNull();
  expect(at("tmp/x", [join(dotfiles, "tmp")])).toBeNull();
});

test("a folder that only starts like ~/Library or a temporary one is a project", async () => {
  await mkdir(join(home, "Library2"));
  expect(folder(join(home, "Library2"))).toBe(join(home, "Library2"));
});

test("an unreadable .git file leaves the folder as it is", async () => {
  const odd = join(home, "odd");
  await mkdir(odd);
  await writeFile(join(odd, ".git"), "not a gitdir");
  expect(folder(odd)).toBe(odd);
});
