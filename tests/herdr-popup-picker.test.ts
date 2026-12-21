import assert from "node:assert/strict";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";

const picker = resolve("dot_local/bin/executable_herdr-popup-picker");

test("p selects Processes and t selects Terminal outside search", () => {
  for (const [key, id] of [["p", "processes"], ["t", "terminal"]]) {
    for (const prompt of ["Launcher › ", "Search › "]) {
      const result = spawnSync("bash", [picker, "--fzf-action", "shortcut", key], {
        encoding: "utf8",
        env: { ...process.env, FZF_PROMPT: prompt },
      });
      assert.equal(result.status, 0, result.stderr);
      if (prompt === "Launcher › ") {
        assert.ok(result.stdout.trim().endsWith(`--choose ${id})`), result.stdout);
      } else {
        assert.equal(result.stdout.trim(), `put(${key})`);
      }
    }
  }
});

test("without the scratch helper, Terminal starts the user shell in the active pane directory", (t) => {
  const root = mkdtempSync(join(tmpdir(), "herdr-popup-terminal-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const worktree = join(root, "active worktree");
  mkdirSync(worktree);
  const shell = join(root, "test shell");
  writeFileSync(shell, '#!/usr/bin/env bash\nprintf "%s\\n" "$@"\npwd -P\n', { mode: 0o755 });
  const result = spawnSync("bash", [picker, "--run", "terminal"], {
    cwd: root,
    encoding: "utf8",
    env: { ...process.env, HOME: root, SHELL: shell, HERDR_ACTIVE_PANE_CWD: worktree },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), `-i\n${worktree}`);
});

test("lazygit starts in the active pane directory", (t) => {
  const root = mkdtempSync(join(tmpdir(), "herdr-popup-picker-test-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));

  const workspace = join(root, "workspace");
  const worktree = join(root, "task-worktree");
  const bin = join(root, "bin");
  mkdirSync(workspace);
  mkdirSync(worktree);
  mkdirSync(bin);

  const lazygit = join(bin, "lazygit");
  writeFileSync(lazygit, "#!/usr/bin/env bash\npwd -P\n");
  chmodSync(lazygit, 0o755);

  const result = spawnSync("bash", [picker, "--run", "git"], {
    cwd: workspace,
    encoding: "utf8",
    env: {
      ...process.env,
      PATH: `${bin}${delimiter}${process.env.PATH ?? ""}`,
      HERDR_ACTIVE_PANE_CWD: worktree,
    },
  });

  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), worktree);
});
