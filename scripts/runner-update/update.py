"""Find a cached runner upgrade and restrict the proposed change to its Nixpkgs input."""

import base64
import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
import sys

FLAKE = Path("nixos/flake.nix")
LOCK = Path("nixos/flake.lock")
CHANNELS = ("nixos-26.11", "nixos-unstable", "nixpkgs-unstable")
PACKAGE = "pkgs/by-name/gi/github-runner/package.nix"
PLANES = {f"{name}-management-plane" for name in ("servacho", "qoax-community", "sugaming")}
SERVICE = "github-runner-management-runner.service"
# A bad release is often found in its first days.
MIN_AGE = dt.timedelta(days=3)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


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


def version(value):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value), "Invalid runner version")
    return tuple(map(int, value.split(".")))


def revision(value):
    require(re.fullmatch("[0-9a-f]{40}", value), "Invalid revision")
    return value


def package_version(rev):
    raw = api(f"repos/NixOS/nixpkgs/contents/{PACKAGE}?ref={revision(rev)}")
    source = base64.b64decode(raw["content"]).decode()
    matches = re.findall(r'^  version = "([0-9.]+)";$', source, re.M)
    require(len(matches) == 1, "Cannot identify the github-runner version")
    version(matches[0])
    return matches[0]


def settled_revision(channel, now):
    """The newest revision that the channel published at least MIN_AGE ago."""
    for push in api(f"repos/NixOS/nixpkgs/activity?ref=refs/heads/{channel}&per_page=100"):
        pushed = dt.datetime.fromisoformat(push["timestamp"].replace("Z", "+00:00"))
        # NixOS only adds to a channel. Another change can withdraw a revision.
        require(push["activity_type"] == "push", f"{channel} was rewritten")
        if now - pushed >= MIN_AGE:
            return revision(push["after"])
    raise ValueError(f"{channel} has no revision that is old enough")


def discover():
    now = dt.datetime.now(dt.timezone.utc)
    current = package_version(json.loads(LOCK.read_text())["nodes"]["runnerPkgs"]["locked"]["rev"])
    releases = api("repos/actions/runner/releases?per_page=100")
    published = {r["tag_name"][1:]: dt.datetime.fromisoformat(r["published_at"].replace("Z", "+00:00"))
                 for r in releases if not r["prerelease"] and not r["draft"]
                 and re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", r["tag_name"])}
    latest = max(published, key=version)
    output("current", current)
    output("latest", latest)
    if version(current) >= version(latest):
        return
    pending = min(date for v, date in published.items() if version(v) > version(current))
    output("age", str((now - pending).days))
    candidates = []
    for channel in CHANNELS:
        try:
            rev = settled_revision(channel, now)
            available = package_version(rev)
        except (ValueError, subprocess.CalledProcessError, KeyError):
            print(f"::warning::Could not read {channel}")
            continue
        print(f"{channel} offers {available}")
        if available in published and now - published[available] >= MIN_AGE:
            candidates.append((available, rev))
    if not candidates:
        print("::warning::No channel offers a published GitHub runner that is old enough")
        return
    available, rev = max(candidates, key=lambda pair: version(pair[0]))
    if version(available) > version(current):
        output("rev", rev)
        output("target", available)


def snapshot():
    return json.loads(run("nix", "eval", "--impure", "--json", "--file",
                          str(Path(__file__).with_name("systems.nix")),
                          env=dict(os.environ, RUNNER_FLAKE=str(FLAKE.parent.resolve()))))


def compare(before, after, target):
    paths = {}
    require(before["planes"].keys() == after["planes"].keys() == PLANES, "Unexpected planes")
    require(before["systems"].keys() == after["systems"].keys(), "System list changed")
    changed = {k for k, v in before["systems"].items() if after["systems"][k] != v}
    require(changed == PLANES, "Expected only the three plane systems to change")
    for host in sorted(PLANES):
        old, new = before["planes"][host], after["planes"][host]
        require(version(old["version"]) < version(new["version"]) == version(target), "Not an upgrade")
        require(old["units"].keys() == new["units"].keys(), "Unit list changed")
        units = {k for k, v in old["units"].items() if new["units"][k] != v}
        require(units == {SERVICE}, f"Unexpected service change on {host}")
        paths[host] = {"before": before["systems"][host], "after": after["systems"][host]}
    require(len({p["binary"] for p in after["planes"].values()}) == 1, "Different runner builds")
    return paths


def updated_files(flake, lock, node, rev):
    original = json.loads(lock)
    old = original["nodes"]["runnerPkgs"]["locked"]["rev"]
    pattern = f'    runnerPkgs.url = "github:NixOS/nixpkgs/{revision(old)}";'
    require(flake.splitlines().count(pattern) == 1, "Unexpected runnerPkgs input")
    updated = flake.replace(pattern, pattern.replace(old, revision(rev)))
    if node is None:
        return updated, None
    ref = {"owner": "NixOS", "repo": "nixpkgs", "type": "github", "rev": rev}
    locked = node["locked"]
    require(node == {"original": ref, "locked": dict(ref, narHash=locked["narHash"],
                                                    lastModified=locked["lastModified"])}, "Unexpected lock node")
    require(re.fullmatch("sha256-[a-zA-Z0-9+/]{43}=", locked["narHash"]), "Invalid NAR hash")
    require(type(locked["lastModified"]) is int, "Invalid lock timestamp")
    original["nodes"]["runnerPkgs"] = node
    return updated, json.dumps(original, indent=2, sort_keys=True) + "\n"


def prepare(rev, target):
    flake, lock = FLAKE.read_text(), LOCK.read_text()
    before = snapshot()
    FLAKE.write_text(updated_files(flake, lock, None, rev)[0])
    run("nix", "flake", "lock", f"path:{FLAKE.parent.resolve()}")
    node = json.loads(LOCK.read_text())["nodes"]["runnerPkgs"]
    require((FLAKE.read_text(), LOCK.read_text()) == updated_files(flake, lock, node, rev),
            "Nix changed an unrelated input")
    after = snapshot()
    paths = compare(before, after, target)
    package = run("nix", "build", "--no-link", "--print-out-paths", "--max-jobs", "0",
                  f"path:{FLAKE.parent.resolve()}#nixosConfigurations.servacho-management-plane"
                  ".config.services.github-runners.management-runner.package")
    require(package == after["planes"]["servacho-management-plane"]["binary"], "Unexpected binary")
    require(run(f"{package}/bin/Runner.Listener", "--version") == target, "Wrong runner version")
    output("node", json.dumps(node, separators=(",", ":")))
    output("paths", json.dumps(paths, separators=(",", ":")))


if __name__ == "__main__":
    if sys.argv[1:] == ["discover"]:
        discover()
    elif sys.argv[1:] == ["prepare"]:
        prepare(os.environ["REV"], os.environ["TARGET"])
    else:
        raise SystemExit("Use discover or prepare")
