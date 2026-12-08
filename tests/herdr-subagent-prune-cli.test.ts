import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../dot_pi/agent/extensions/herdr-subagent/prune.mjs', import.meta.url));

test('standalone retention runner previews by default and only applies with explicit consent', (t) => {
  const root = mkdtempSync(join(tmpdir(), 'subagent-prune-cli-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const id = '11111111-1111-4111-8111-111111111111';
  const store = join(root, 'subagents');
  const taskDir = join(store, id);
  mkdirSync(taskDir, { recursive: true });
  const sessions = join(root, 'sessions');
  mkdirSync(sessions);
  const parent = join(sessions, 'parent.jsonl');
  writeFileSync(parent, [
    { type: 'session', id: 'parent' },
    { type: 'custom_message', id: 'ack', parentId: null, customType: 'subagent_result', content: 'done', details: { id, status: 'completed' } },
  ].map((row) => JSON.stringify(row)).join('\n'));
  const manifest = join(taskDir, 'task.json');
  const original = JSON.stringify({ id, agentSessionId: id, parentSessionId: 'parent', parentSessionFile: parent,
    parentEntryId: null, status: 'completed', cleaned: true, resultDirectory: taskDir,
    resultFile: join(taskDir, 'result.json'), stateFile: join(taskDir, 'state.json') });
  writeFileSync(manifest, original);
  const run = (...args: string[]) => spawnSync(process.execPath, ['--experimental-strip-types', cli, ...args], {
    cwd: tmpdir(), env: { ...process.env, PI_CODING_AGENT_DIR: root }, encoding: 'utf8',
  });
  for (const args of [[], ['--dry-run']]) {
    const r = run(...args);
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /Preview: .*eligible=1/);
    assert.equal(readFileSync(manifest, 'utf8'), original);
  }
  assert.equal(run('--apply', 'extra').status, 2);
  const config = join(store, 'retention.json');
  writeFileSync(config, '{"retentionDays":-1}');
  assert.equal(run('--apply').status, 1);
  writeFileSync(config, '{"retentionDays":0}');
  assert.equal(run('--apply').status, 0);
  assert.equal(readFileSync(manifest, 'utf8'), original);
  writeFileSync(config, '{"retentionDays":2}');
  const applied = run('--apply');
  assert.equal(applied.status, 0, applied.stderr);
  assert.match(applied.stdout, /Cleanup: retentionDays=2, eligible=1/);
  assert.ok(JSON.parse(readFileSync(manifest, 'utf8')).retentionEligibleAt > 0);
});
