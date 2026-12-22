import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import test from "node:test";

const bridge = resolve("dot_local/bin/executable_notify-send");

test("only WSL selects system delivery and deploys the Herdr notification bridge", () => {
  for (const [os, osrelease] of [["linux", "microsoft-standard-WSL2"], ["linux", "arch"], ["windows", ""], ["darwin", ""]]) {
    const wsl = osrelease.includes("WSL");
    const render = (file: string) => execFileSync("chezmoi", ["execute-template", "--source", process.cwd(),
      "--override-data", JSON.stringify({ chezmoi: { os, kernel: { osrelease }, osRelease: { id: "arch" } } }),
      "--file", file], { encoding: "utf8" });
    assert.equal(/\[ui\.toast\]\s+delivery = "system"/.test(render("dot_config/herdr/config.toml.tmpl")), wsl);
    assert.equal(render(".chezmoiignore").split("\n").includes(".local/bin/notify-send"), !wsl);
  }
});

test("Rex receives one native notification on the controlling tty even with Herdr's stdio redirected", {
  skip: process.platform !== "linux",
}, () => {
  const command = 'exec bash "$BRIDGE" --app-name Herdr -- "$TITLE" "$BODY" </dev/null >/dev/null 2>&1';
  const output = execFileSync("script", ["-qec", command, "/dev/null"], {
    env: {
      ...process.env, BRIDGE: bridge, PATH: "/usr/bin:/bin", SHELL: "/bin/bash", LANG: "C.UTF-8",
      TERM_PROGRAM: "rex", REX_BLOCK: "block:work", TITLE: "Pi; done", BODY: "café\x07\x1b]9;other\x1b\\",
    }, encoding: "utf8",
  });
  assert.equal(output, "\x1b]777;notify;Pi  done;café  ]9 other \\\x1b\\");
});

test("outside Rex, notify-send passes title and body as data, never as PowerShell source", (t) => {
  const bin = mkdtempSync(join(tmpdir(), "herdr-notify-"));
  t.after(() => rmSync(bin, { recursive: true, force: true }));
  writeFileSync(join(bin, "powershell.exe"), `#!/bin/bash
printf '%s\\0' "$WSLENV" "$HERDR_TOAST_TITLE" "$HERDR_TOAST_BODY" "$@"
`, { mode: 0o755 });
  const title = 'Pi <done> & "review" $(exit 1)';
  for (const body of [[], ["--work · café\n$env:USERNAME"]]) {
    const output = execFileSync("bash", [bridge, "--app-name", "Herdr", "--", title, ...body], {
      env: { ...process.env, TERM_PROGRAM: "xterm-256", PATH: `${bin}:${process.env.PATH}`, WSLENV: "OTHER/u" }, encoding: "utf8",
    });
    const [env, text, detail, ...args] = output.split("\0");
    assert.ok(env.split(":").includes("OTHER/u"));
    assert.ok(env.split(":").includes("HERDR_TOAST_TITLE/w"));
    assert.ok(env.split(":").includes("HERDR_TOAST_BODY/w"));
    assert.equal(text, title);
    assert.equal(detail, body[0] ?? "");
    for (const value of [title, ...body]) assert.ok(!args.join(" ").includes(value));
  }
});
