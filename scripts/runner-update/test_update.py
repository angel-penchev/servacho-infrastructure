import copy
import datetime as dt
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import update


class Discovery(unittest.TestCase):
    def discover(self, current, channels):
        now = dt.datetime.now(dt.timezone.utc)
        releases = [
            {"tag_name": "v" + v, "draft": False, "prerelease": False,
             "published_at": (now - dt.timedelta(days=days)).isoformat()}
            for v, days in [("2.10.0", 9), ("2.11.0", 1)]
        ]
        pushes = [{"after": digit * 40, "activity_type": "push",
                   "timestamp": (now - dt.timedelta(days=days)).isoformat()}
                  for digit, days in [("b", 1), ("a", 4), ("c", 9)]]
        output = {}
        with patch.object(update, "api", side_effect=[releases] + [pushes] * 3), \
             patch.object(update, "package_version", side_effect=[current] + channels), \
             patch.object(update, "output", side_effect=output.__setitem__):
            update.discover()
        return output

    def test_newest_channel_and_oldest_pending_release(self):
        found = self.discover("2.9.9", ["2.10.0", "2.11.0", "2.10.0"])
        self.assertEqual(found["target"], "2.10.0")
        self.assertEqual(found["age"], "9")
        self.assertEqual(found["rev"], "a" * 40)

    def test_no_downgrade_or_unreleased_build(self):
        self.assertNotIn("target", self.discover("2.10.0", ["2.10.0", "2.9.9", "2.12.0"]))
        self.assertNotIn("rev", self.discover("2.11.0", []))

    def test_unrelated_package_or_host_change(self):
        old = {"planes": {}, "systems": {"ingress": "same"}}
        for name in update.PLANES:
            old["planes"][name] = {"units": {update.SERVICE: "old", "ssh": "same"},
                                   "binary": "old", "version": "2.9.9"}
            old["systems"][name] = "old"
        new = copy.deepcopy(old)
        for name in update.PLANES:
            new["systems"][name] = "new"
            new["planes"][name]["version"] = "2.10.0"
            new["planes"][name]["units"][update.SERVICE] = "new"
        self.assertEqual(update.compare(old, new, "2.10.0").keys(), update.PLANES)
        new["systems"]["ingress"] = "changed"
        with self.assertRaises(ValueError):
            update.compare(old, new, "2.10.0")
        new["systems"]["ingress"] = "same"
        new["planes"]["servacho-management-plane"]["units"]["ssh"] = "changed"
        with self.assertRaises(ValueError):
            update.compare(old, new, "2.10.0")

    def test_publisher_rejects_another_source(self):
        node = json.loads(update.LOCK.read_text())["nodes"]["runnerPkgs"]
        rev = node["locked"]["rev"]
        node["locked"]["owner"] = "somebody-else"
        with self.assertRaises(ValueError):
            update.updated_files(update.FLAKE.read_text(), update.LOCK.read_text(), node, rev)


class SavedPlan(unittest.TestCase):
    def setUp(self):
        self.paths = {}
        self.plan = {"format_version": "1.2", "checks": [{"status": "pass"}],
                     "output_changes": {"keys": {"actions": ["no-op"]}}, "resource_changes": []}
        for prefix, plane in [("root_plane", "servacho"),
                              ("qoax_community.module.plane[0]", "qoax-community"),
                              ("sugaming.module.plane[0]", "sugaming")]:
            host = plane + "-management-plane"
            self.paths[host] = {"before": "old-" + host, "after": "new-" + host}
            self.plan["resource_changes"].append({
                "address": f"module.{prefix}.module.deploy.null_resource.nixos-rebuild",
                "mode": "managed", "type": "null_resource",
                "change": {"actions": ["delete", "create"],
                           "before": {"triggers": {"store_path": "old-" + host}},
                           "after": {"triggers": {"store_path": "new-" + host}}}})

    def accepted(self, plan, partial=False):
        result = subprocess.run(["jq", "-er", "--argjson", "paths", json.dumps(self.paths),
                                 "-f", Path(__file__).with_name("plan.jq")],
                                text=True, input=json.dumps(plan), capture_output=True)
        self.assertNotIn("secret", result.stdout + result.stderr)
        return result.returncode == 0 and result.stdout.strip() == f"partial={str(partial).lower()}"

    def test_expected_switches_and_reads(self):
        self.plan["resource_changes"].append({"address": "data.external.read", "mode": "data", "change": {"actions": ["read"]}})
        self.assertTrue(self.accepted(self.plan))

    def test_no_unrelated_changes_or_unknown_checks(self):
        for change in ({"resource_drift": [{"address": "secret"}]}, {"checks": []},
                       {"checks": None}, {"errored": True}, {"checks": [{"status": "unknown"}]},
                       {"checks": [{"status": "fail"}]}, {"output_changes": {"a": {"actions": ["update"]}}},
                       {"resource_changes": self.plan["resource_changes"][1:]}):
            with self.subTest(change=change):
                self.assertFalse(self.accepted(self.plan | change))

    def test_one_extra_vm_or_import(self):
        for change in ({"actions": ["delete", "create"]}, {"actions": ["update"]},
                       {"actions": ["no-op"], "importing": {"id": "secret"}}):
            item = {"address": "proxmox_virtual_environment_vm.this", "mode": "managed", "change": change}
            self.assertFalse(self.accepted(self.plan | {"resource_changes": self.plan["resource_changes"] + [item]}))

    def test_recovery_requires_the_tested_target(self):
        change = self.plan["resource_changes"][0]["change"]
        change["actions"] = ["no-op"]
        self.assertFalse(self.accepted(self.plan, partial=True))
        change["before"] = change["after"]
        self.assertTrue(self.accepted(self.plan, partial=True))
        self.assertFalse(self.accepted(self.plan))

    def test_tainted_switch_can_only_retry_the_same_target(self):
        switch = self.plan["resource_changes"][1]
        switch["action_reason"] = "replace_because_tainted"
        self.assertFalse(self.accepted(self.plan, partial=True))
        switch["change"]["before"] = copy.deepcopy(switch["change"]["after"])
        self.assertTrue(self.accepted(self.plan, partial=True))
        self.assertFalse(self.accepted(self.plan))
        switch["change"]["after"]["triggers"]["store_path"] = "secret"
        self.assertFalse(self.accepted(self.plan, partial=True))

    def test_replacement_at_target_without_taint_is_rejected(self):
        switch = self.plan["resource_changes"][1]
        switch["change"]["before"] = switch["change"]["after"]
        self.assertFalse(self.accepted(self.plan, partial=True))
        self.assertFalse(self.accepted(self.plan))

    def test_wrong_store_path(self):
        self.plan["resource_changes"][0]["change"]["after"]["triggers"]["store_path"] = "secret"
        self.assertFalse(self.accepted(self.plan))
