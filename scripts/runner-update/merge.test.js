const assert = require('node:assert/strict');
const test = require('node:test');
const merge = require('./merge');

function fixture() {
  Object.assign(process.env, { HEAD_SHA: 'head', TREE: 'tree', PR: '3', TARGET: '2.10.0' });
  const repo = { full_name: 'owner/repo' };
  const pr = {
    state: 'open', draft: false, user: { login: 'github-actions[bot]' },
    base: { repo, ref: 'main', sha: 'base' },
    head: { repo, ref: 'bot/management-runner-2.10.0', sha: 'head' },
    title: 'fix(nixos): update the management runners to 2.10.0',
    mergeable: true, mergeable_state: 'clean',
  };
  const commit = { parents: [{ sha: 'base' }, { sha: 'head' }], tree: { sha: 'tree' } };
  const state = { pr, commit, main: 'base', reviews: [], merged: false };
  const github = {
    paginate: async () => state.reviews,
    rest: {
      git: {
        getRef: async () => ({ data: { object: { sha: state.main } } }),
        getCommit: async () => ({ data: commit }),
      },
      pulls: {
        get: async () => ({ data: pr }),
        merge: async ({ sha }) => {
          assert.equal(sha, 'head');
          state.merged = true;
          state.main = 'merged';
          return { data: { merged: true, sha: 'merged' } };
        },
      },
    },
  };
  state.run = delay => merge({ github, delay, context: { repo, sha: 'base' } });
  return state;
}

test('merges the checked commit and accepts the matching tree', async () => {
  const state = fixture();
  await state.run();
  assert.ok(state.merged);
});

test('rejects a stale base, another head, blocked reviews and edited PRs', async () => {
  for (const change of [
    s => s.main = 'new base',
    s => s.pr.head.sha = 'new head',
    s => s.pr.draft = true,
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

test('blocks apply if the tree or base changed during merge', async () => {
  for (const change of [s => s.commit.tree.sha = 'changed', s => s.commit.parents[0].sha = 'changed']) {
    const state = fixture();
    change(state);
    await assert.rejects(state.run, /Do not apply/);
    assert.ok(state.merged);
  }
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
