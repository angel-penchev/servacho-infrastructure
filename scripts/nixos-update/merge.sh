#!/usr/bin/env bash
# Checks out the merge of Dependabot's commit into main, as GitHub will make
# it, and prints its tree. With TREE set, the tree must be that one: each job
# then works on the files that the first job checked.
set -euo pipefail
: "${BASE:?commit of main}" "${HEAD:?commit of the pull request}"

git fetch --quiet --no-tags origin "$BASE" "$HEAD"
git checkout --quiet --detach "$BASE"
git -c user.name=check -c user.email=check@localhost -c core.hooksPath=/dev/null \
  merge --quiet --no-ff --no-edit "$HEAD" >&2
tree=$(git rev-parse 'HEAD^{tree}')
if [[ -n ${TREE:-} && $tree != "$TREE" ]]; then
  echo "::error::The merge gives another tree than the one that was checked." >&2
  exit 1
fi
echo "$tree"
