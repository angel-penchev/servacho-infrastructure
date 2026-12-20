const { execFileSync } = require('node:child_process');
const { setTimeout: sleep } = require('node:timers/promises');

function fastForward(base, head) {
  // The PR merge endpoint checks only the head. The lease also checks the
  // base when Git receives the update. Only a direct child can reach here.
  const credentials = '!f() { if test "$1" = get; then printf "username=x-access-token\\npassword=%s\\n" "$GH_TOKEN"; fi; }; f';
  execFileSync('git', ['-c', 'credential.helper=', '-c', 'credential.helper=' + credentials,
    'push', '--force-with-lease=refs/heads/main:' + base, 'origin', head + ':refs/heads/main'],
    { stdio: ['ignore', 'inherit', 'inherit'] });
}

async function applyStatus(github, context, state) {
  await github.rest.repos.createCommitStatus({
    ...context.repo, sha: process.env.HEAD_SHA, context: 'Management runner apply', state,
    target_url: context.serverUrl + '/' + process.env.GITHUB_REPOSITORY + '/actions/runs/' + context.runId,
    description: state === 'success' ? 'Applied the checked runner plan.' : 'Waiting for the checked runner plan to finish.',
  });
}

async function merge({ github, context, delay = sleep, push = fastForward }) {
  const { HEAD_SHA, TREE, TARGET, PR } = process.env;
  const repo = context.repo;
  const pulls = { ...repo, pull_number: Number(PR) };
  const main = async () => (await github.rest.git.getRef({ ...repo, ref: 'heads/main' })).data.object.sha;
  const { data: commit } = await github.rest.git.getCommit({ ...repo, commit_sha: HEAD_SHA });
  if (commit.tree.sha !== TREE || commit.parents.length !== 1 || commit.parents[0].sha !== context.sha) {
    throw Error('The update must be the tested tree on the exact base.');
  }

  // Re-run failed jobs keeps the original build outputs and run ID. Never
  // resume a different deployment or apply to a newer main.
  if (Number(process.env.GITHUB_RUN_ATTEMPT) > 1 && await main() === HEAD_SHA) {
    const { data: statuses } = await github.rest.repos.listCommitStatusesForRef({ ...repo, ref: HEAD_SHA });
    const status = statuses.find(s => s.context === 'Management runner apply');
    const url = context.serverUrl + '/' + process.env.GITHUB_REPOSITORY + '/actions/runs/' + context.runId;
    if (status?.state !== 'pending' || status.creator.login !== 'github-actions[bot]' || status.target_url !== url) {
      throw Error('No pending apply for this run.');
    }
    return;
  }
  if (process.env.PARTIAL === 'true') throw Error('Partial switches require a pending apply.');

  // GitHub calculates mergeability in the background on the first request.
  let { data: pr } = await github.rest.pulls.get(pulls);
  for (let attempt = 0; pr.mergeable === null && attempt < 4; attempt++) {
    await delay(5000);
    ({ data: pr } = await github.rest.pulls.get(pulls));
  }
  if (pr.state !== 'open' || pr.draft || pr.user.login !== 'github-actions[bot]' ||
      pr.head.repo.full_name !== pr.base.repo.full_name || pr.base.ref !== 'main' ||
      pr.head.ref !== 'bot/management-runner-' + TARGET + '-' + context.sha + '-' + TREE || pr.head.sha !== HEAD_SHA ||
      pr.title !== 'fix(nixos): update the management runners to ' + TARGET ||
      pr.base.sha !== context.sha || pr.mergeable !== true || !['clean', 'unstable'].includes(pr.mergeable_state)) {
    throw Error('The runner PR changed or is blocked. Inspect it before retrying.');
  }
  // An approval-gated copy of a check can be pending even after the
  // same check passed in this run. An actual failure still blocks the merge.
  const checks = await github.paginate(github.rest.checks.listForRef, { ...repo, ref: HEAD_SHA });
  const { data: combined } = await github.rest.repos.getCombinedStatusForRef({ ...repo, ref: HEAD_SHA });
  if (combined.state === 'failure' || checks.some(check =>
    check.conclusion && !['success', 'neutral', 'skipped', 'action_required'].includes(check.conclusion))) {
    throw Error('A check failed on the runner update.');
  }
  const reviews = await github.paginate(github.rest.pulls.listReviews, pulls);
  const { data: branch } = await github.rest.repos.getBranch({ ...repo, branch: 'main' });
  if (reviews.some(review => review.state === 'CHANGES_REQUESTED') ||
      branch.protected !== false || branch.commit.sha !== context.sha) {
    throw Error('Review requested changes, main moved or branch protection requires a manual merge.');
  }
  await applyStatus(github, context, 'pending');
  push(context.sha, HEAD_SHA);
  if (await main() !== HEAD_SHA) throw Error('main changed. Do not apply the saved plan.');
}

module.exports = { merge, applyStatus, fastForward };
