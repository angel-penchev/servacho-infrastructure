import copy
import datetime as dt
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import select_update as select

NOW = dt.datetime(2027, 1, 5, 1, 30, tzinfo=dt.timezone.utc)
REPO = {"full_name": "o/r"}


def lock():
    source = {"owner": "NixOS", "repo": "nixpkgs", "type": "github"}
    return {"version": 7, "root": "root", "nodes": {
        "nixpkgsNext": {"locked": source | {"rev": "a" * 40, "narHash": "old", "lastModified": 1},
                        "original": source | {"ref": "nixos-26.11"}},
        "runnerPkgs": {"locked": {"rev": "c" * 40}},
        "root": {"inputs": {"nixpkgsNext": "nixpkgsNext"}}}}


def moved():
    new = lock()
    new["nodes"]["nixpkgsNext"]["locked"] |= {"rev": "b" * 40, "narHash": "new", "lastModified": 2}
    return new


class Pull(unittest.TestCase):
    def setUp(self):
        self.args = dict(
            pull={"state": "open", "draft": False, "base": {"ref": "main", "repo": REPO},
                  "head": {"sha": "h", "repo": REPO}, "user": {"login": select.BOT, "type": "Bot"}},
            commits=[{"sha": "h", "author": {"login": select.BOT}, "committer": {"login": "web-flow"},
                      "commit": {"verification": {"verified": True}}}],
            files=[{"filename": select.LOCK, "status": "modified"}])

    def refused(self, **change):
        with self.assertRaises(select.Refused):
            select.check_pull(**(self.args | change))

    def test_accepts_dependabot(self):
        select.check_pull(**self.args)

    def test_refuses_other_authors_and_sources(self):
        pull, commit = self.args["pull"], self.args["commits"][0]
        self.refused(pull=pull | {"user": {"login": "mallory", "type": "User"}})
        self.refused(pull=pull | {"head": {"sha": "h", "repo": {"full_name": "mallory/r"}}})
        self.refused(pull=pull | {"head": {"sha": "h", "repo": None}})
        self.refused(pull=pull | {"draft": True})
        self.refused(commits=[commit, commit])
        with self.assertRaises(select.NotNow):
            select.check_pull(**(self.args | {"commits": [commit | {"sha": "other"}]}))
        self.refused(commits=[commit | {"author": None}])
        self.refused(commits=[commit | {"committer": {"login": "mallory"}}])
        self.refused(commits=[commit | {"committer": None}])
        self.refused(commits=[commit | {"commit": {"verification": {"verified": False}}}])

    def test_refuses_other_files(self):
        lock_file = self.args["files"][0]
        self.refused(files=[lock_file, {"filename": "nixos/flake.nix", "status": "modified"}])
        self.refused(files=[])


class Lock(unittest.TestCase):
    def test_accepts_one_newer_revision(self):
        self.assertEqual(select.check_lock(lock(), moved()), ("nixos-26.11", "b" * 40))

    def test_refuses_everything_else(self):
        def change(path, value):
            new = moved()
            node = new
            for key in path[:-1]:
                node = node[key]
            node[path[-1]] = value
            return new

        nixpkgs = ["nodes", "nixpkgsNext"]
        for new in (lock(),
                    change([*nixpkgs, "locked", "owner"], "mallory"),
                    change([*nixpkgs, "locked", "rev"], "main"),
                    change([*nixpkgs, "locked", "lastModified"], 0),
                    change([*nixpkgs, "locked", "url"], "https://example.org"),
                    change([*nixpkgs, "original", "ref"], "nixos-27.05"),
                    change(["nodes", "runnerPkgs", "locked", "rev"], "d" * 40),
                    change(["nodes", "extra"], {}),
                    change(["root"], "nixpkgsNext")):
            with self.subTest(new=new), self.assertRaises(select.Refused):
                select.check_lock(lock(), new)

    def test_refuses_another_branch_on_both_sides(self):
        old, new = lock(), moved()
        for side in (old, new):
            side["nodes"]["nixpkgsNext"]["original"]["ref"] = "nixos-unstable"
        with self.assertRaises(select.Refused):
            select.check_lock(old, new)


class Age(unittest.TestCase):
    def check(self, *history, rev="b" * 40):
        select.check_age([{"after": digit * 40, "activity_type": kind,
                           "timestamp": (NOW - dt.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")}
                          for digit, days, kind in history], rev, NOW)

    def test_three_days(self):
        self.check(("c", 1, "push"), ("b", 3, "push"), ("a", 9, "push"))
        with self.assertRaises(select.NotNow):
            self.check(("b", 2.9, "push"))

    def test_withdrawn_or_unknown(self):
        for history in ([("a", 2, "force_push"), ("b", 4, "push")], [("a", 4, "push")], [("b", 4, "force_push")], []):
            with self.subTest(history=history), self.assertRaises(select.Refused):
                self.check(*history)
        # NixOS published it again.
        self.check(("b", 4, "push"), ("a", 5, "force_push"), ("b", 6, "push"))


class Systems(unittest.TestCase):
    def test_hosts_and_their_checks(self):
        hosts = [{"name": "ingress"}, {"name": "minecraft"}]
        before = {"minecraft": "1", "ingress": "1", "ingress-haproxy": "1", "vaultwarden": "1"}
        with patch.object(select, "HOSTS", hosts):
            names, found = select.changed(before, before | {"minecraft": "2", "ingress": "2", "ingress-haproxy": "2"})
            self.assertEqual([h["name"] for h in found], ["ingress", "minecraft"])
            self.assertEqual(found[0]["after"], "2")
            self.assertIn("ingress-haproxy", names)
            for after in (before | {"vaultwarden": "2"}, before | {"new": "1"}):
                with self.assertRaises(select.Refused):
                    select.changed(before, after)


class Waiting(unittest.TestCase):
    def reason(self, issues=(), pulls=()):
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "o/r"}), \
             patch.object(select, "api", side_effect=lambda path: list(issues if "/issues?" in path else pulls)):
            with self.assertRaises(select.NotNow) as caught:
                select.select(NOW)
        return str(caught.exception)

    def test_waits_without_an_error(self):
        pull = {"number": 2, "user": {"login": select.BOT}, "head": {"ref": "dependabot/nix/nixos/x"}}
        self.assertIn("issue #1", self.reason(issues=[{"number": 1}], pulls=[pull]))
        self.assertIn("has 0", self.reason(pulls=[pull | {"user": {"login": "mallory"}}]))
        self.assertIn("has 2", self.reason(pulls=[pull, pull]))

    def test_retries_github(self):
        answers = [subprocess.CalledProcessError(1, "gh"), "[]"]
        with patch.object(select, "run", side_effect=answers), patch.object(select.time, "sleep"):
            self.assertEqual(select.api("x"), [])


class Merge(unittest.TestCase):
    """merge.sh on a real repository, with another one as GitHub."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.work = str(Path(self.tmp.name, "work"))
        origin = str(Path(self.tmp.name, "origin"))
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", origin], check=True)
        subprocess.run(["git", "-C", origin, "config", "uploadpack.allowAnySHA1InWant", "true"], check=True)
        subprocess.run(["git", "clone", "-q", origin, self.work], check=True, capture_output=True)
        self.base = self.commit("lock", "1")
        self.git("push", "-q", "origin", "HEAD:refs/heads/main")
        self.head = self.commit("lock", "2")
        self.git("push", "-q", "origin", "HEAD:refs/heads/bot")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", self.work, "-c", "user.name=t", "-c", "user.email=t@t", *args],
                                       text=True).strip()

    def commit(self, name, text):
        Path(self.work, name).write_text(text)
        self.git("add", name)
        self.git("-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "build: x")
        return self.git("rev-parse", "HEAD")

    def merge(self, *args, **env):
        out = Path(self.tmp.name, "output")
        out.write_text("")
        done = subprocess.run(["bash", str(Path(__file__).with_name("merge.sh").resolve()), *args], cwd=self.work,
                              env=os.environ | {"BASE": self.base, "HEAD": self.head, "GH_TOKEN": "secret",
                                                "GITHUB_OUTPUT": str(out)} | env, text=True, capture_output=True)
        self.assertNotIn("secret", done.stdout + done.stderr)
        return done.returncode, done.stdout.strip(), out.read_text()

    def main(self):
        return self.git("ls-remote", "origin", "refs/heads/main").split()[0]

    def test_publishes_the_checked_merge(self):
        code, tree, _ = self.merge()
        self.assertEqual(code, 0)
        self.assertEqual(self.merge(TREE=tree)[0], 0)
        self.assertNotEqual(self.merge(TREE="0" * 40)[0], 0)
        self.assertEqual(self.merge("publish")[::2], (0, "merged=true\n"))
        self.assertEqual(self.main(), self.git("rev-parse", "HEAD"))
        self.assertEqual(self.git("rev-parse", "HEAD^1", "HEAD^2").split(), [self.base, self.head])

    def test_a_push_whose_answer_gets_lost(self):
        self.merge()
        merged = self.git("rev-parse", "HEAD")
        self.git("push", "-q", "origin", "HEAD:refs/heads/main")
        self.assertEqual(self.merge("publish")[::2], (0, "merged=true\n"))
        # Somebody pushed on top of it before the check.
        self.git("checkout", "-q", "-b", "top")
        self.git("push", "-q", "origin", f"{self.commit('other', '1')}:refs/heads/main")
        self.git("checkout", "-q", merged)
        self.assertNotEqual(self.merge("publish")[0], 0)

    def test_a_git_that_cannot_compare(self):
        self.git("checkout", "-q", self.base)
        other = self.commit("other", "1")
        self.merge()
        self.git("push", "-q", "origin", f"{other}:refs/heads/main")
        tools = Path(self.tmp.name, "bin")
        tools.mkdir()
        fake = tools / "git"
        fake.write_text(f'#!/bin/sh\n[ "$1" != merge-base ] || exit 128\nexec "{shutil.which("git")}" "$@"\n')
        fake.chmod(0o755)
        code, _, out = self.merge("publish", PATH=f"{tools}:{os.environ['PATH']}")
        self.assertNotEqual(code, 0)
        self.assertEqual(out, "")

    def test_a_push_that_github_refuses(self):
        self.merge()
        hook = Path(self.tmp.name, "origin", "hooks", "pre-receive")
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        self.assertNotEqual(self.merge("publish")[0], 0)
        self.assertEqual(self.main(), self.base)

    def test_leaves_a_main_that_moved(self):
        self.git("checkout", "-q", self.base)
        other = self.commit("other", "1")
        self.merge()
        self.git("push", "-q", "origin", f"{other}:refs/heads/main")
        self.assertEqual(self.merge("publish")[::2], (0, ""))
        self.assertEqual(self.main(), other)


class SavedPlan(unittest.TestCase):
    def setUp(self):
        self.hosts = [{"module": "module.minecraft", "after": "/nix/store/new"}]
        self.address = "module.minecraft.module.deploy.null_resource.nixos-rebuild"
        self.plan = {"format_version": "1.2", "output_changes": {"a": {"actions": ["no-op"]}},
                     "checks": [{"status": "unknown"}], "resource_changes": [
                         {"address": "module.minecraft.data.external.build", "mode": "data",
                          "change": {"actions": ["read"]}},
                         {"address": self.address, "mode": "managed",
                          "change": {"actions": ["delete", "create"],
                                     "after": {"triggers": {"store_path": "/nix/store/new"}}}}]}

    def accepted(self, plan):
        result = subprocess.run(["jq", "-e", "--argjson", "hosts", json.dumps(self.hosts),
                                 "-f", str(Path(__file__).with_name("plan.jq"))],
                                text=True, input=json.dumps(plan), capture_output=True)
        self.assertIn(result.stdout.strip(), ("true", "false"), result.stderr)
        return result.returncode == 0

    def test_only_the_checked_switch(self):
        self.assertTrue(self.accepted(self.plan))
        vm = {"address": "module.minecraft.proxmox_virtual_environment_vm.this", "mode": "managed"}
        for change in ({"actions": ["update"]}, {"actions": ["delete", "create"]},
                       {"actions": ["no-op"], "importing": {"id": "1"}}):
            extra = self.plan["resource_changes"] + [vm | {"change": change}]
            self.assertFalse(self.accepted(self.plan | {"resource_changes": extra}))
        for change in ({"deferred_changes": [{}]}, {"checks": [{"status": "fail"}]}, {"errored": True},
                       {"output_changes": {"a": {"actions": ["update"]}}},
                       {"resource_changes": self.plan["resource_changes"][:1]}):
            with self.subTest(change=change):
                self.assertFalse(self.accepted(self.plan | change))

    def test_no_hosts(self):
        self.hosts = []
        self.assertFalse(self.accepted(self.plan | {"resource_changes": []}))

    def test_another_system(self):
        plan = copy.deepcopy(self.plan)
        plan["resource_changes"][1]["change"]["after"]["triggers"]["store_path"] = "/nix/store/other"
        self.assertFalse(self.accepted(plan))


if __name__ == "__main__":
    unittest.main()
