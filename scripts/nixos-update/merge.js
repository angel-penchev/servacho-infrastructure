// Merges Dependabot's pull request. Then it checks that main has the tree
// that was built, before anything is deployed.
module.exports = async ({ github, context, core }) => {
  const { BASE, HEAD, TREE, NUMBER } = process.env;
  const repo = context.repo;
  const main = async () => (await github.rest.git.getRef({ ...repo, ref: 'heads/main' })).data.object.sha;
  if (await main() !== BASE) {
    core.notice('main moved. A later run starts again.');
    return;
  }
  const { data: merge } = await github.rest.pulls.merge({
    ...repo, pull_number: Number(NUMBER), sha: HEAD, merge_method: 'merge',
  });
  const { data: commit } = await github.rest.git.getCommit({ ...repo, commit_sha: merge.sha });
  if (commit.tree.sha !== TREE || commit.parents[0].sha !== BASE || await main() !== merge.sha) {
    throw Error('main changed during the merge. Nothing was deployed.');
  }
  core.setOutput('merged', 'true');
};
