"""Find Dependabot's nixpkgs pull request and check that it can be merged without a person."""

import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
from zoneinfo import ZoneInfo

LOCK = "nixos/flake.lock"
HOSTS = json.loads(Path(__file__).with_name("hosts.json").read_text())
LABEL = "nixos-update"
BOT = "dependabot[bot]"
MIN_AGE = dt.timedelta(days=3)
# GitHub starts scheduled runs hours late, so the run checks the time itself.
NIGHT = range(1, 6)
ZONE = ZoneInfo("Europe/Sofia")


class Refused(ValueError):
    """The pull request needs a person."""


def require(condition, reason):
    if not condition:
        raise Refused(reason)


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def api(path):
    return json.loads(run("gh", "api", path))


def output(name, value):
    require("\n" not in value and "\r" not in value, "Invalid workflow output")
    print(f"{name}={value}")
    if os.getenv("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"{name}={value}", file=out)


def check_pull(pull, commits, files, reviews, checks):
    require(pull["state"] == "open" and not pull["draft"] and pull["base"]["ref"] == "main",
            "The pull request is closed, a draft, or not for main")
    require(pull["user"]["login"] == BOT and pull["user"]["type"] == "Bot", "Dependabot did not open it")
    require((pull["head"]["repo"] or {}).get("full_name") == pull["base"]["repo"]["full_name"],
            "It comes from a fork")
    require(len(commits) == 1, "It has more than Dependabot's one commit")
    commit = commits[0]
    require(commit["sha"] == pull["head"]["sha"], "Its head moved during the check")
    require((commit["author"] or {}).get("login") == BOT and commit["commit"]["verification"]["verified"],
            "Dependabot did not sign its commit")
    require([f["filename"] for f in files] == [LOCK] and files[0]["status"] == "modified",
            f"It changes more than {LOCK}")
    require(not any(r["state"] == "CHANGES_REQUESTED" for r in reviews), "A review requests changes")
    failed = [c["name"] for c in checks
              if c["conclusion"] not in (None, "success", "neutral", "skipped")]
    require(not failed, f"A check failed: {', '.join(failed)}")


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
    pushes = [a for a in activity if a["after"] == rev and a["activity_type"] == "push"]
    require(pushes, "The revision was never published as this NixOS release")
    published = min(dt.datetime.fromisoformat(a["timestamp"].replace("Z", "+00:00")) for a in pushes)
    require(now - published >= MIN_AGE, f"The revision is from {published}. Wait three days.")


def changed(before, after):
    """Returns the changed checks, and the changed hosts in the order of hosts.json."""
    require(before.keys() == after.keys(), "The list of systems changed")
    names = [k for k in before if before[k] != after[k]]
    hosts = [h for h in HOSTS if h["name"] in names]
    known = {h["name"] for h in hosts}
    # A check that belongs to a host has the host's name in front.
    other = [n for n in names if n not in known and not any(n.startswith(k + "-") for k in known)]
    require(not other, f"It changes systems that are not in hosts.json: {', '.join(other)}")
    return names, [h | {"before": before[h["name"]], "after": after[h["name"]]} for h in hosts]


def systems():
    return json.loads(run("nix", "eval", "--json", f"path:{Path('nixos').resolve()}#checks.x86_64-linux",
                          "--apply", "builtins.mapAttrs (_: check: check.outPath)"))


def merge(base, head):
    """Checks out the merge, as GitHub will make it, and returns its tree."""
    tree = run("bash", str(Path(__file__).with_name("merge.sh")), env=dict(os.environ, BASE=base, HEAD=head))
    require(run("git", "diff", "--name-only", base, "HEAD").splitlines() == [LOCK],
            f"The merge changes more than {LOCK}")
    return tree


def deadline(now, scheduled):
    """The deploy can wait behind other runs, so it also needs the end of the night."""
    if not scheduled:
        return now + dt.timedelta(hours=3)
    return now.astimezone(ZONE).replace(hour=NIGHT.stop, minute=0, second=0, microsecond=0)


def select(now):
    repo = os.environ["GITHUB_REPOSITORY"]
    scheduled = os.environ["GITHUB_EVENT_NAME"] == "schedule"
    if scheduled and now.astimezone(ZONE).hour not in NIGHT:
        print("It is not night in Sofia.")
        return
    issues = api(f"repos/{repo}/issues?state=open&labels={LABEL}")
    if issues:
        print(f"::warning::The updates wait until issue #{issues[0]['number']} is closed.")
        return
    pulls = [p for p in api(f"repos/{repo}/pulls?state=open&base=main&per_page=100")
             if p["user"]["login"] == BOT and p["head"]["ref"].startswith("dependabot/nix/")]
    if not pulls:
        print("Dependabot has no nixpkgs update open.")
        return
    require(len(pulls) == 1, "Dependabot has more than one nixpkgs update open")
    number, head = pulls[0]["number"], pulls[0]["head"]["sha"]
    path = f"repos/{repo}/pulls/{number}"
    check_pull(api(path), api(f"{path}/commits"), api(f"{path}/files"), api(f"{path}/reviews?per_page=100"),
               api(f"repos/{repo}/commits/{head}/check-runs?per_page=100")["check_runs"])
    base = api(f"repos/{repo}/branches/main")["commit"]["sha"]
    run("git", "fetch", "--no-tags", "origin", base)
    run("git", "checkout", "--detach", base)
    lock, old = json.loads(Path(LOCK).read_text()), systems()
    tree = merge(base, head)
    ref, rev = check_lock(lock, json.loads(Path(LOCK).read_text()))
    check_age(api(f"repos/NixOS/nixpkgs/activity?ref=refs/heads/{ref}&per_page=100"), rev, now)
    names, hosts = changed(old, systems())
    for name, value in [("number", str(number)), ("head", head), ("base", base), ("tree", tree),
                        ("deadline", str(int(deadline(now, scheduled).timestamp()))),
                        ("checks", json.dumps(names)), ("hosts", json.dumps(hosts, separators=(",", ":")))]:
        output(name, value)


if __name__ == "__main__":
    try:
        select(dt.datetime.now(dt.timezone.utc))
    except Refused as error:
        raise SystemExit(f"::error::{error}")
