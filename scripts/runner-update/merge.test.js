const assert = require('node:assert/strict');
const test = require('node:test');
const { merge, applyStatus, fastForward } = require('./merge');

function fixture() {
  Object.assign(process.env, { HEAD_SHA: 'head', TREE: 'tree', PR: '3', TARGET: '2.10.0', GITHUB_REPOSITORY: 'owner/repo',
    PARTIAL: 'false', GITHUB_RUN_ATTEMPT: '1' });
  const repo = { full_name: 'owner/repo' };
  const pr = {
    state: 'open', draft: false, user: { login: 'github-actions[bot]' },
    base: { repo, ref: 'main', sha: 'base' },
    head: { repo, ref: 'bot/management-runner-2.10.0-base-tree', sha: 'head' },
    title: 'fix(nixos): update the management runners to 2.10.0',
    mergeable: true, mergeable_state: 'clean',
  };
  const commit = { parents: [{ sha: 'base' }], tree: { sha: 'tree' } };
  const state = { pr, commit, main: 'base', reviews: [], checks: [], merged: false, protected: false, statuses: [] };
  const github = {
    paginate: async endpoint => endpoint === 'checks' ? state.checks : state.reviews,
    rest: {
      git: {
        getRef: async () => ({ data: { object: { sha: state.main } } }),
        getCommit: async () => ({ data: commit }),
      },
      checks: { listForRef: 'checks' },
      repos: {
        getCombinedStatusForRef: async () => ({ data: { state: 'pending' } }),
        getBranch: async () => ({ data: { protected: state.protected, commit: { sha: state.main } } }),
        createCommitStatus: async status => state.statuses.unshift({ ...status, creator: { login: 'github-actions[bot]' } }),
        listCommitStatusesForRef: async () => ({ data: state.statuses }),
      },
      pulls: { get: async () => ({ data: pr }) },
    },
  };
  const context = { repo, sha: 'base', serverUrl: 'https://github.com', runId: 123 };
  state.push = (base, head) => {
    assert.equal(base, state.main);
    assert.equal(head, 'head');
    state.merged = true;
    state.main = head;
  };
  state.run = delay => merge({ github, delay, context, push: state.push });
  state.finish = () => applyStatus(github, context, 'success');
  return state;
}

test('merges the checked commit and accepts the matching tree', async () => {
  const state = fixture();
  await state.run();
  assert.ok(state.merged);
  assert.equal(state.statuses[0].state, 'pending');
  await state.finish();
  assert.equal(state.statuses[0].state, 'success');
});

test('rejects a stale base, another head, blocked reviews and edited PRs', async () => {
  for (const change of [
    s => s.main = 'new base',
    s => s.pr.head.sha = 'new head',
    s => s.pr.draft = true,
    s => s.checks.push({ conclusion: 'failure' }),
    s => s.pr.head.ref = 'bot/management-runner-2.10.0-stale-tree',
    s => s.pr.head.ref = 'bot/management-runner-2.10.0-base-other',
    s => s.protected = true,
    s => s.commit.tree.sha = 'changed',
    s => s.commit.parents[0].sha = 'changed',
    s => process.env.PARTIAL = 'true',
    s => s.pr.mergeable_state = 'blocked',
    s => s.pr.user.login = 'someone',
    s => s.reviews.push({ state: 'CHANGES_REQUESTED' }),
  ]) {
    const state = fixture();
    change(state);
    await assert.rejects(state.run);
    assert.ok(!state.merged);
  }
});

test('permits a mergeable bot PR with approval-gated duplicate workflows', async () => {
  const state = fixture();
  state.pr.mergeable_state = 'unstable';
  state.checks.push({ conclusion: 'action_required' });
  await state.run();
  assert.ok(state.merged);
});

test('rejects a race after the checked fast-forward', async () => {
  const state = fixture();
  state.push = () => { state.main = 'moved'; };
  await assert.rejects(state.run, /Do not apply/);
  assert.equal(state.statuses[0].state, 'pending');
});

test('only the original run can resume an unfinished apply on its own head', async () => {
  const state = fixture();
  await state.run();
  process.env.GITHUB_RUN_ATTEMPT = '2';
  process.env.PARTIAL = 'true';
  state.push = () => assert.fail('must not push again');
  await state.run();
  const url = state.statuses[0].target_url;
  state.statuses[0].target_url = 'another run';
  await assert.rejects(state.run);
  state.statuses[0].target_url = url;
  await state.finish();
  await assert.rejects(state.run);
});

test('waits for GitHub to calculate mergeability and bounds the wait', async () => {
  const ready = fixture();
  ready.pr.mergeable = null;
  await ready.run(async () => { ready.pr.mergeable = true; });
  assert.ok(ready.merged);
  const pending = fixture();
  pending.pr.mergeable = null;
  let waits = 0;
  await assert.rejects(() => pending.run(async () => { waits++; }));
  assert.equal(waits, 4);
  assert.ok(!pending.merged);
});

test('Git refuses to move main if the remote changed after the last read', () => {
  const { execFileSync } = require('node:child_process');
  const fs = require('node:fs');
  const cwd = process.cwd();
  const dir = fs.mkdtempSync(require('node:path').join(require('node:os').tmpdir(), 'runner-test-'));
  const git = (...args) => execFileSync('git', args, { encoding: 'utf8' }).trim();
  try {
    process.chdir(dir);
    git('init', '-q', '-b', 'main');
    git('init', '-q', '--bare', 'remote.git');
    git('remote', 'add', 'origin', dir + '/remote.git');
    git('config', 'user.email', 'test@example.org');
    git('config', 'user.name', 'Test');
    git('commit', '-q', '--allow-empty', '-m', 'base');
    const base = git('rev-parse', 'HEAD');
    git('push', '-q', 'origin', 'main');
    git('commit', '-q', '--allow-empty', '-m', 'first');
    const first = git('rev-parse', 'HEAD');
    git('switch', '-q', '--detach', base);
    git('commit', '-q', '--allow-empty', '-m', 'second');
    fastForward(base, first);
    assert.throws(() => fastForward(base, git('rev-parse', 'HEAD')));
    assert.equal(git('--git-dir=remote.git', 'rev-parse', 'main'), first);
  } finally {
    process.chdir(cwd);
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
