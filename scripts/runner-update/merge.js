module.exports = async ({ github, context, delay = require("node:timers/promises").setTimeout }) => {
  const { HEAD_SHA, TREE, TARGET, PR } = process.env;
  const repo = context.repo;
  const pulls = { ...repo, pull_number: Number(PR) };
  const main = async () => (await github.rest.git.getRef({ ...repo, ref: 'heads/main' })).data.object.sha;
  // GitHub calculates mergeability in the background on the first request.
  let { data: pr } = await github.rest.pulls.get(pulls);
  for (let attempt = 0; pr.mergeable === null && attempt < 4; attempt++) {
    await delay(5000);
    ({ data: pr } = await github.rest.pulls.get(pulls));
  }
  if (pr.state !== 'open' || pr.draft || pr.user.login !== 'github-actions[bot]' ||
      pr.head.repo.full_name !== pr.base.repo.full_name || pr.base.ref !== 'main' ||
      pr.head.ref !== 'bot/management-runner-' + TARGET || pr.head.sha !== HEAD_SHA ||
      pr.title !== 'fix(nixos): update the management runners to ' + TARGET ||
      pr.base.sha !== context.sha || pr.mergeable !== true || pr.mergeable_state !== 'clean') {
    throw Error('The runner PR changed or is blocked. Inspect it before retrying.');
  }
  const reviews = await github.paginate(github.rest.pulls.listReviews, pulls);
  if (reviews.some(review => review.state === 'CHANGES_REQUESTED') || await main() !== context.sha) {
    throw Error('Review requested changes or main moved.');
  }
  const { data: result } = await github.rest.pulls.merge({
    ...pulls, sha: HEAD_SHA, merge_method: 'merge',
    commit_title: 'chore: merge the management runner update to ' + TARGET,
  });
  if (!result.merged) throw Error('GitHub did not merge the runner update.');
  const { data: commit } = await github.rest.git.getCommit({ ...repo, commit_sha: result.sha });
  if (commit.tree.sha !== TREE || commit.parents.length !== 2 ||
      commit.parents[0].sha !== context.sha || commit.parents[1].sha !== HEAD_SHA ||
      await main() !== result.sha) {
    throw Error('The merged tree or its parents changed. Do not apply the saved plan.');
  }
};
