"""Reconstruct the two-file change on a fresh checkout. Never execute a downloaded patch."""

import json
import os

from update import FLAKE, LOCK, api, output, require, revision, run, updated_files, version


def publish():
    repo = os.environ["GITHUB_REPOSITORY"]
    base = revision(os.environ["GITHUB_SHA"])
    rev = revision(os.environ["REV"])
    target = os.environ["TARGET"]
    version(target)
    title = f"fix(nixos): update the management runners to {target}"
    require(run("git", "rev-parse", "HEAD") == base == api(f"repos/{repo}/branches/main")["commit"]["sha"],
            "main moved. Start a new update from main.")
    flake, lock = updated_files(FLAKE.read_text(), LOCK.read_text(), json.loads(os.environ["NODE"]), rev)
    FLAKE.write_text(flake)
    LOCK.write_text(lock)
    run("git", "add", "--", FLAKE, LOCK)
    run("git", "diff", "--cached", "--check")
    require(set(run("git", "diff", "--cached", "--name-only").splitlines()) == {str(FLAKE), str(LOCK)},
            "Unexpected files")
    tree = revision(run("git", "write-tree"))
    branch = f"bot/management-runner-{target}-{base}-{tree}"
    run("git", "config", "user.name", "github-actions[bot]")
    run("git", "config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com")
    run("git", "-c", "core.hooksPath=.githooks", "commit", "-m", title)
    owner = repo.split("/")[0]
    prs = api(f"repos/{repo}/pulls?state=all&head={owner}:{branch}&base=main")
    ref = f"refs/heads/{branch}"
    if run("git", "ls-remote", "origin", ref):
        run("git", "fetch", "--no-tags", "origin", ref)
        require(run("git", "show", "-s", "--format=%P:%T", "FETCH_HEAD") == f"{base}:{tree}",
                "The bot branch differs. Review it before retrying.")
        head = revision(run("git", "rev-parse", "FETCH_HEAD"))
    else:
        require(not prs, "A closed bot PR exists for this version. Review it before retrying.")
        head = revision(run("git", "rev-parse", "HEAD"))
        run("git", "push", "origin", f"HEAD:{ref}")
    if prs:
        pr = prs[0]
        require(pr["state"] == "open" and pr["head"]["sha"] == head and not pr["draft"]
                and pr["user"]["login"] == "github-actions[bot]" and pr["title"] == title,
                "The pull request is closed or has changed")
    else:
        body = f"""### Description
Update the three management runners to {target}. Keep the host NixOS packages at their current revision.

### Referenced Issue
No separate issue.

### Type of Change
- [x] Bug fix
- [ ] New feature / Infrastructure addition
- [ ] Documentation update

### Breaking Changes
- [x] **No**, this change is fully backwards-compatible and safe to deploy independently.
- [ ] **Yes**, this change requires downstream updates, manual intervention, or downtime (explain below).

### Validation
The Linux runner reported {target}. Only the three runner units changed. The updater checks the saved OpenTofu plan before it merges.

### Additional Context / Visuals
[Update run](https://github.com/{repo}/actions/runs/{os.environ["GITHUB_RUN_ID"]}). If the run stops, inspect the plan before any manual merge.
"""
        raw = run("gh", "api", f"repos/{repo}/pulls", "--input", "-",
                  input=json.dumps({"head": branch, "base": "main", "title": title, "body": body}))
        pr = json.loads(raw)
    output("head", head)
    output("tree", tree)
    output("number", str(int(pr["number"])))


if __name__ == "__main__":
    publish()
