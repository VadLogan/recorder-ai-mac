// 021: which project folder this server's session works in, for the app's status side channel. Never part of a tool's output.
import { existsSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, isAbsolute, join, resolve, sep } from "node:path";

/** `dir` with symlinks resolved, so a project has one path; undefined when it doesn't exist. */
function real(dir: string): string | undefined {
  try {
    return realpathSync.native(dir);
  } catch {
    return undefined;
  }
}

/**
 * The top level of the git repo around `dir`, else `dir`. A linked worktree gives its main repo's folder.
 * Reads `.git` itself: on a Mac without the developer tools, running `git` opens an install dialog.
 */
function repoTop(dir: string): string {
  for (let top = dir; ; top = dirname(top)) {
    const git = join(top, ".git");
    if (existsSync(git)) return mainRepo(top, git) ?? top;
    if (dirname(top) === top) return dir;
  }
}

/** For a linked worktree, `.git` is a file naming `<main>/.git/worktrees/<name>`, whose `commondir` leads to `<main>/.git`. */
function mainRepo(top: string, git: string): string | undefined {
  if (statSync(git).isDirectory()) return;
  const dir = /^gitdir: (.+)$/m.exec(readFileSync(git, "utf8"))?.[1]?.trim();
  if (!dir) return;
  const gitDir = isAbsolute(dir) ? dir : resolve(top, dir);
  const common = join(gitDir, "commondir");
  if (!existsSync(common)) return; // a submodule, or a repo with its git folder elsewhere
  const main = real(resolve(gitDir, readFileSync(common, "utf8").trim()));
  return main && basename(main) === ".git" ? dirname(main) : undefined; // a bare repo has no folder to work in
}

/**
 * The session's project folder: `CLAUDE_PROJECT_DIR`, else the working directory, as its repo's top level.
 * Null for `/`, the home folder, and anything under `~/Library` (Claude's scratch workspaces) or the temporary folders.
 */
export function projectFolder(
  env: Record<string, string | undefined> = process.env,
  cwd = () => process.cwd(),
  home = homedir(),
  temporary = [tmpdir(), "/tmp", "/var/tmp", "/var/folders"],
): string | null {
  try {
    const dir = real(env.CLAUDE_PROJECT_DIR || cwd());
    if (!dir) return null;
    const homeDir = real(home) ?? home;
    const refused = (path: string) => path === "/" || path === homeDir;
    const top = repoTop(dir);
    const project = refused(top) ? dir : top; // a home folder kept in git doesn't hide the folders in it (B-060)
    if (refused(project)) return null;
    const inside = (parent: string) => project === parent || project.startsWith(parent + sep);
    return [join(homeDir, "Library"), ...temporary].some((p) => inside(real(p) ?? p)) ? null : project;
  } catch (e) {
    console.error(`recorder: project folder unknown: ${e}`);
    return null;
  }
}
