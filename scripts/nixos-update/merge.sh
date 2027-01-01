#!/usr/bin/env bash
# Merges Dependabot's commit into main:
#   merge.sh           checks out the merge and prints its tree. With TREE set,
#                      the tree must be that one: each job then works on the
#                      files that the first job checked.
#   merge.sh publish   makes that merge the new main
set -euo pipefail
: "${BASE:?commit of main}" "${HEAD:?commit of the pull request}"

if [[ ${1:-} == publish ]]; then
  : "${GH_TOKEN:?}" "${GITHUB_OUTPUT:?}"
  # The merge button of GitHub accepts a main that moved, and then main gets a
  # tree that nobody checked. The lease makes Git compare main with BASE at the
  # moment of the push.
  # shellcheck disable=SC2016
  if git -c credential.helper= \
    -c credential.helper='!f() { if test "$1" = get; then printf "username=x-access-token\npassword=%s\n" "$GH_TOKEN"; fi; }; f' \
    push --force-with-lease="refs/heads/main:$BASE" origin HEAD:refs/heads/main; then
    echo "merged=true" >>"$GITHUB_OUTPUT"
    exit 0
  fi
  # GitHub can accept a push whose answer gets lost. Only a main without this
  # merge is a reason to end without an error, because the hosts must then get
  # their deploy, or a person must know.
  main=$(git ls-remote --exit-code origin refs/heads/main | cut -f1)
  if [[ $main == "$(git rev-parse HEAD)" ]]; then
    echo "merged=true" >>"$GITHUB_OUTPUT"
    exit 0
  fi
  git fetch --quiet --no-tags origin "$main"
  # 1 is the answer "no". Git gives another code if it cannot tell.
  contains=0
  git merge-base --is-ancestor HEAD "$main" || contains=$?
  if [[ $main == "$BASE" || $contains != 1 ]]; then
    echo "::error::The push of the merge failed, or its result is not known." >&2
    exit 1
  fi
  echo "::notice::main moved, so nothing was updated. A later run starts again."
  exit 0
fi

git fetch --quiet --no-tags origin "$BASE" "$HEAD"
git checkout --quiet --detach "$BASE"
git -c user.name='github-actions[bot]' -c user.email=41898282+github-actions[bot]@users.noreply.github.com \
  -c core.hooksPath=/dev/null merge --quiet --no-ff \
  -m "Merge pull request #${NUMBER:-0} from Dependabot" -m "$(git log -1 --format=%s "$HEAD")" "$HEAD" >&2
tree=$(git rev-parse 'HEAD^{tree}')
if [[ -n ${TREE:-} && $tree != "$TREE" ]]; then
  echo "::error::The merge gives another tree than the one that was checked." >&2
  exit 1
fi
echo "$tree"
