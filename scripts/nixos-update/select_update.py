"""Find Dependabot's nixpkgs pull request and check that it can be merged without a person."""

import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
import time

LOCK = "nixos/flake.lock"
HOSTS = json.loads(Path(__file__).with_name("hosts.json").read_text())
LABEL = "nixos-update"
BOT = "dependabot[bot]"
MIN_AGE = dt.timedelta(days=3)


class Refused(ValueError):
    """The pull request needs a person. The workflow opens an issue."""


class NotNow(Exception):
    """A later run can succeed without a person."""


def require(condition, reason):
    if not condition:
        raise Refused(reason)


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def api(path):
    for attempt in range(4):
        try:
            return json.loads(run("gh", "api", path))
        except subprocess.CalledProcessError:
            if attempt == 3:
                raise
            time.sleep(10 * 2 ** attempt)


def output(name, value):
    require("\n" not in value and "\r" not in value, "Invalid workflow output")
    print(f"{name}={value}")
    if os.getenv("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"{name}={value}", file=out)


def check_pull(pull, commits, files):
    """Reviews and checks do not count. Anybody can review a public pull
    request, and this workflow builds the systems itself. To stop an update,
    close the pull request."""
    require(pull["state"] == "open" and not pull["draft"] and pull["base"]["ref"] == "main",
            "The pull request is closed, a draft, or not for main")
    require(pull["user"]["login"] == BOT and pull["user"]["type"] == "Bot", "Dependabot did not open it")
    require((pull["head"]["repo"] or {}).get("full_name") == pull["base"]["repo"]["full_name"],
            "It comes from a fork")
    require(len(commits) == 1, "It has more than Dependabot's one commit")
    commit = commits[0]
    if commit["sha"] != pull["head"]["sha"]:
        raise NotNow("Dependabot changed the pull request during the check.")
    # Anybody can write Dependabot's address as the author. GitHub signs only
    # the commits that it makes itself, with web-flow as the committer.
    require((commit["author"] or {}).get("login") == BOT and commit["commit"]["verification"]["verified"]
            and (commit["committer"] or {}).get("login") == "web-flow", "Dependabot did not make its commit")
    require([f["filename"] for f in files] == [LOCK] and files[0]["status"] == "modified",
            f"It changes more than {LOCK}")


def check_lock(before, after):
    """Returns the locked source that moved. Only the revision of one nixpkgs branch can move."""
    require(before.keys() == after.keys() and before["nodes"].keys() == after["nodes"].keys()
            and all(before[k] == after[k] for k in before if k != "nodes"), "The lock has other inputs")
    moved = [k for k in before["nodes"] if before["nodes"][k] != after["nodes"][k]]
    require(len(moved) == 1, "The lock moves more than one input, or none")
    old, new = before["nodes"][moved[0]], after["nodes"][moved[0]]
    require(old["original"] == new["original"] and old.keys() == new.keys() == {"locked", "original"},
            "The input follows another source")
    original = new["original"]
    require(original.keys() == {"owner", "repo", "ref", "type"}
            and (original["type"], original["owner"], original["repo"]) == ("github", "NixOS", "nixpkgs")
            and re.fullmatch(r"nixos-\d\d\.(05|11)", original["ref"]), "The input is not a NixOS release")
    locked = new["locked"]
    require(old["locked"].keys() == locked.keys()
            and all(locked[k] == v for k, v in old["locked"].items()
                    if k not in ("rev", "narHash", "lastModified")), "The lock names another source")
    require(re.fullmatch("[0-9a-f]{40}", locked["rev"]), "Invalid revision")
    require(locked["lastModified"] > old["locked"]["lastModified"], "The revision is not newer")
    return original["ref"], locked["rev"]


def check_age(activity, rev, now):
    """GitHub records the push. A commit date is free text, so it proves nothing."""
    place = next((i for i, a in enumerate(activity) if a["after"] == rev and a["activity_type"] == "push"), None)
    require(place is not None, "The revision was never published as this NixOS release")
    # The newest entry is first. NixOS only adds to a release branch, so any
    # other change after the revision can mean that NixOS withdrew it.
    require(all(a["activity_type"] == "push" for a in activity[:place]), "NixOS rewrote the release branch")
    published = dt.datetime.fromisoformat(activity[place]["timestamp"].replace("Z", "+00:00"))
    if now - published < MIN_AGE:
        raise NotNow(f"The revision is from {published}. It must be three days old.")


def changed(before, after):
    """Returns the changed checks, and the changed hosts in the order of hosts.json."""
    require(before.keys() == after.keys(), "The list of systems changed")
    names = [k for k in before if before[k] != after[k]]
    hosts = [h for h in HOSTS if h["name"] in names]
    known = {h["name"] for h in HOSTS}
    # A check that belongs to a host has the host's name in front.
    other = [n for n in names if n not in known and not any(n.startswith(k + "-") for k in known)]
    require(not other, f"It changes systems that are not in hosts.json: {', '.join(other)}")
    return names, [h | {"before": before[h["name"]], "after": after[h["name"]]} for h in hosts]


def systems():
    return json.loads(run("nix", "eval", "--json", f"path:{Path('nixos').resolve()}#checks.x86_64-linux",
                          "--apply", "builtins.mapAttrs (_: check: check.outPath)"))


def merge(base, head):
    """Checks out the merge, as GitHub will make it, and returns its tree."""
    try:
        tree = run("bash", str(Path(__file__).with_name("merge.sh")), env=dict(os.environ, BASE=base, HEAD=head))
    except subprocess.CalledProcessError:
        raise NotNow("The pull request conflicts with main. Dependabot rebases it.") from None
    if tree == run("git", "rev-parse", f"{base}^{{tree}}"):
        raise NotNow("main already has this revision. Dependabot closes the pull request.")
    require(run("git", "diff", "--name-only", base, "HEAD").splitlines() == [LOCK],
            f"The merge changes more than {LOCK}")
    return tree


def select(now):
    repo = os.environ["GITHUB_REPOSITORY"]
    issues = api(f"repos/{repo}/issues?state=open&labels={LABEL}")
    if issues:
        raise NotNow(f"The updates wait until issue #{issues[0]['number']} is closed.")
    pulls = [p for p in api(f"repos/{repo}/pulls?state=open&base=main&per_page=100")
             if p["user"]["login"] == BOT and p["head"]["ref"].startswith("dependabot/nix/")]
    if len(pulls) != 1:
        raise NotNow(f"Dependabot has {len(pulls)} nixpkgs updates open.")
    number = pulls[0]["number"]
    path = f"repos/{repo}/pulls/{number}"
    output("number", str(number))
    pull = api(path)
    head = pull["head"]["sha"]
    check_pull(pull, api(f"{path}/commits"), api(f"{path}/files"))
    base = api(f"repos/{repo}/branches/main")["commit"]["sha"]
    run("git", "fetch", "--no-tags", "origin", base)
    run("git", "checkout", "--detach", base)
    lock, old = json.loads(Path(LOCK).read_text()), systems()
    tree = merge(base, head)
    ref, rev = check_lock(lock, json.loads(Path(LOCK).read_text()))
    check_age(api(f"repos/NixOS/nixpkgs/activity?ref=refs/heads/{ref}&per_page=100"), rev, now)
    names, hosts = changed(old, systems())
    if not hosts:
        raise NotNow("The revision changes no host.")
    for name, value in [("head", head), ("base", base), ("tree", tree), ("checks", json.dumps(names)),
                        ("hosts", json.dumps(hosts, separators=(",", ":")))]:
        output(name, value)
    output("ready", "true")


if __name__ == "__main__":
    try:
        select(dt.datetime.now(dt.timezone.utc))
    except NotNow as reason:
        print(f"::notice::{reason}")
    except Refused as error:
        output("refused", str(error))
        raise SystemExit(f"::error::{error}")
