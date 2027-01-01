import copy
import datetime as dt
import json
from pathlib import Path
import subprocess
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
            commits=[{"sha": "h", "author": {"login": select.BOT}, "commit": {"verification": {"verified": True}}}],
            files=[{"filename": select.LOCK, "status": "modified"}],
            reviews=[], checks=[{"name": "a", "conclusion": "success"}, {"name": "b", "conclusion": None}])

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
        self.refused(commits=[commit | {"sha": "other"}])
        self.refused(commits=[commit | {"author": None}])
        self.refused(commits=[commit | {"commit": {"verification": {"verified": False}}}])

    def test_refuses_other_files_reviews_and_failures(self):
        lock_file = self.args["files"][0]
        self.refused(files=[lock_file, {"filename": "nixos/flake.nix", "status": "modified"}])
        self.refused(files=[])
        self.refused(reviews=[{"state": "CHANGES_REQUESTED"}])
        self.refused(checks=[{"name": "a", "conclusion": "failure"}])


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
    def check(self, days, kind="push", rev="b" * 40):
        stamp = (NOW - dt.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")
        select.check_age([{"after": "b" * 40, "activity_type": kind, "timestamp": stamp}], rev, NOW)

    def test_three_days(self):
        self.check(3)
        for args in ((2.9,), (9, "force_push"), (9, "push", "a" * 40)):
            with self.subTest(args=args), self.assertRaises(select.Refused):
                self.check(*args)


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


class Time(unittest.TestCase):
    def outcome(self, now, event="schedule", issues=()):
        seen = []
        env = {"GITHUB_REPOSITORY": "o/r", "GITHUB_EVENT_NAME": event}
        with patch.dict("os.environ", env), \
             patch.object(select, "api", side_effect=lambda p: seen.append(p) or (list(issues) if "issues" in p else [])):
            select.select(now)
        return len(seen)

    def test_night_in_sofia(self):
        self.assertEqual(self.outcome(NOW), 2)
        self.assertEqual(self.outcome(NOW.replace(hour=8)), 0)
        self.assertEqual(self.outcome(NOW.replace(hour=8), "workflow_dispatch"), 2)
        # 04:00 UTC is 06:00 in winter and 07:00 in summer.
        self.assertEqual(self.outcome(NOW.replace(hour=4)), 0)
        self.assertEqual(self.outcome(NOW.replace(month=7, hour=22)), 2)

    def test_an_open_issue_stops_the_updates(self):
        self.assertEqual(self.outcome(NOW, issues=[{"number": 1}]), 1)

    def test_deadline(self):
        self.assertEqual(select.deadline(NOW, True), NOW.replace(hour=4, minute=0))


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
        for change in ({"resource_drift": [{}]}, {"checks": [{"status": "fail"}]}, {"errored": True},
                       {"output_changes": {"a": {"actions": ["update"]}}},
                       {"resource_changes": self.plan["resource_changes"][:1]}):
            with self.subTest(change=change):
                self.assertFalse(self.accepted(self.plan | change))

    def test_another_system(self):
        plan = copy.deepcopy(self.plan)
        plan["resource_changes"][1]["change"]["after"]["triggers"]["store_path"] = "/nix/store/other"
        self.assertFalse(self.accepted(plan))


if __name__ == "__main__":
    unittest.main()
