"""Runs deploy.sh against stand-ins for ssh, tofu, curl and bao. The stand-in host keeps its state in files."""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

HERE = Path(__file__).parent
OLD, NEW = "/nix/store/old", "/nix/store/new"

SSH = r'''#!/usr/bin/env bash
script=$(cat)
arg=${!#}
get() { cat "$STATE/$1"; }
set_() { echo "$2" >"$STATE/$1"; }
case $script in
  *'nix-env -p'*)
    if [[ $MODE == hung && $script != *'pkill -f '*'flock '*'nix-env -p'* ]]; then exit 1; fi
    [[ $script == *'flock '*'can_return "$1"'*'nix-env -p'* ]] || exit 1
    [[ $MODE != one-way ]] || exit 3
    [[ $MODE != lost-restore ]] || exit 255
    echo "restore $arg" >>"$STATE/log"; set_ profile "$arg" ;;
  *'systemctl reboot'*)
    echo reboot >>"$STATE/log"
    if [[ $MODE == dead && $(get profile) == /nix/store/new ]]; then set_ down 1; fi
    set_ boot_id "$(($(get boot_id) + 1))"; set_ current "$(get profile)"; set_ booted "$(get profile)"
    exit 255 ;;
  *boot_id*) [[ ! -e $STATE/down ]] && get boot_id ;;
  *'for part in'*)
    [[ $MODE != lost-probe ]] || exit 255
    if [[ $(get booted) == $(get current) || $MODE == same-kernel ]]; then echo same; fi ;;
  *is-system-running*)
    [[ ! -e $STATE/down && $(get current) == "$arg" ]] || exit 1
    [[ ($MODE != sick-switch && $MODE != sick-state && $MODE != one-way && $MODE != lost-restore) || $arg != /nix/store/new ]] || exit 1
    [[ $MODE != sick-boot || $arg != /nix/store/new || $(get booted) != /nix/store/new ]] ;;
  *'if busy'*) if [[ $MODE == busy || ($MODE == joins-late && -s $STATE/log) ]]; then echo busy; elif [[ $MODE == silent ]]; then exit 255; else echo idle; fi ;;
  *'readlink /run/current-system'*) get current ;;
esac
'''

TOFU = r'''#!/usr/bin/env bash
case "$*" in
  *' show -json') [[ $MODE != sick-state ]] || exit 1; cat "$STATE/tofu.json" ;;
  *' show '*) cat "$STATE/plan.json" ;;
  *' apply '*)
    echo apply >>"$STATE/log"
    if [[ $MODE == sick-apply || $MODE == hung ]]; then
      echo '{"values":{"root_module":{"child_modules":[{"resources":[{"tainted":true,
        "address":"module.minecraft.module.deploy.null_resource.nixos-rebuild"}]}]}}}' >"$STATE/tofu.json"
      exit 1
    fi
    echo /nix/store/new | tee "$STATE/current" >"$STATE/profile" ;;
  *' untaint '*) echo untaint >>"$STATE/log"; [[ $MODE != sick-state ]] ;;
esac
'''

CURL = r'''#!/usr/bin/env bash
case "$*" in
  *'-X GET'*/tasks/*) echo '{"data":{"status":"stopped","exitstatus":"OK"}}' ;;
  *'-X GET'*) echo '{"data":[{"name":"nixos_update_1"},{"name":"mine"},{"name":"current"}]}' ;;
  *'-X POST'*)
    [[ $MODE != no-snapshot ]] || { echo full; exit 22; }
    echo snapshot >>"$STATE/log"; echo '{"data":"UPID:node:1:"}' ;;
  *'-X DELETE'*) url=$(grep -o 'https://[^ ]*' <<<"$*")
    echo "delete ${url##*/}" >>"$STATE/log"; echo '{"data":"UPID:node:1:"}' ;;
esac
'''


class Deploy(unittest.TestCase):
    def run_deploy(self, command, mode="", after=NEW, deadline="9999999999"):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            bin_dir, state = tmp / "bin", tmp / "state"
            bin_dir.mkdir()
            state.mkdir()
            for name, text in (("ssh", SSH), ("tofu", TOFU), ("curl", CURL),
                               ("sleep", "#!/bin/sh\n"), ("bao", "#!/bin/sh\necho secret\n")):
                (bin_dir / name).write_text(text)
                (bin_dir / name).chmod(0o755)
            for name, value in (("current", OLD), ("booted", OLD), ("profile", OLD), ("boot_id", "1"), ("log", "")):
                (state / name).write_text(value + "\n" if value else "")
            (state / "tofu.json").write_text("{}")
            (state / "plan.json").write_text(json.dumps({"format_version": "1.2", "resource_changes": [
                {"address": "module.minecraft.module.deploy.null_resource.nixos-rebuild",
                 "change": {"actions": ["delete", "create"], "after": {"triggers": {"store_path": after}}}}]}))
            host = json.loads((HERE / "hosts.json").read_text())[0] | {"before": OLD, "after": NEW}
            env = os.environ | {"PATH": f"{bin_dir}:{os.environ['PATH']}", "STATE": str(state), "MODE": mode,
                                "HOSTS": json.dumps([host]), "RUNNER_TEMP": str(tmp), "BAO": "bao",
                                "VAULT_ADDR": "x", "VAULT_TOKEN": "x", "DEADLINE": deadline,
                                "GITHUB_OUTPUT": str(tmp / "output"), "GITHUB_STEP_SUMMARY": str(tmp / "summary")}
            done = subprocess.run(["bash", str(HERE / "deploy.sh"), command], env=env, text=True,
                                  capture_output=True, timeout=60)
            self.assertNotIn("secret", done.stdout + done.stderr)
            read = lambda p: p.read_text() if p.exists() else ""
            return (done.returncode, read(state / "log").split("\n")[:-1], read(state / "current").strip(),
                    read(tmp / "summary") + read(tmp / "output"))

    def test_prepare_makes_a_snapshot_and_keeps_others(self):
        result, log, current, text = self.run_deploy("prepare")
        self.assertEqual((result, log, current), (0, ["snapshot", "delete nixos_update_1"], OLD))
        self.assertIn("ready=true", text)

    def test_prepare_waits(self):
        for args in ({"mode": "busy"}, {"mode": "silent"}, {"deadline": "1"}):
            with self.subTest(args=args):
                result, log, current, text = self.run_deploy("prepare", **args)
                self.assertEqual((result, log, current), (0, [], OLD))
                self.assertNotIn("ready", text)

    def test_prepare_looks_again_after_the_snapshot(self):
        result, log, _, text = self.run_deploy("prepare", "joins-late")
        self.assertEqual((result, log[0]), (0, "snapshot"))
        self.assertNotIn("ready", text)

    def test_prepare_refuses(self):
        for args in ({"after": "/nix/store/other"}, {"mode": "no-snapshot"}):
            with self.subTest(args=args):
                result, log, _, text = self.run_deploy("prepare", **args)
                self.assertNotEqual(result, 0)
                self.assertEqual(log, [])
                self.assertNotIn("ready", text)

    def test_update_with_and_without_restart(self):
        self.assertEqual(self.run_deploy("roll")[:3], (0, ["apply", "reboot"], NEW))
        self.assertEqual(self.run_deploy("roll", "same-kernel")[:3], (0, ["apply"], NEW))

    def test_a_lost_probe_causes_a_restart(self):
        self.assertEqual(self.run_deploy("roll", "lost-probe")[:3], (0, ["apply", "reboot"], NEW))

    def test_a_failure_brings_the_old_system_back(self):
        for mode, end in (("sick-apply", ["reboot", "untaint"]), ("hung", ["reboot", "untaint"]),
                          ("sick-switch", ["reboot"]), ("sick-boot", ["reboot"])):
            with self.subTest(mode=mode):
                result, log, current, text = self.run_deploy("roll", mode)
                self.assertNotEqual(result, 0)
                self.assertEqual(log[-len(end) - 1:], [f"restore {OLD}", *end])
                self.assertEqual(current, OLD)
                self.assertIn("runs its previous system again", text)

    def test_a_host_that_cannot_return_stays_on_the_new_system(self):
        result, log, current, text = self.run_deploy("roll", "one-way")
        self.assertNotEqual(result, 0)
        self.assertEqual((log, current), (["apply"], NEW))
        self.assertIn("the new system stays", text)

    def test_a_lost_connection_restarts_nothing(self):
        result, log, current, text = self.run_deploy("roll", "lost-restore")
        self.assertNotEqual(result, 0)
        self.assertEqual((log, current), (["apply"], NEW))
        self.assertIn("needs a person", text)

    def test_a_late_user_gets_time_but_the_host_gets_the_update(self):
        self.assertEqual(self.run_deploy("roll", "busy")[:3], (0, ["apply", "reboot"], NEW))

    def test_the_rollback_stops_only_the_switch_of_the_apply(self):
        pattern, = re.findall(r"^pkill -f '(.+)' ", (HERE / "deploy.sh").read_text(), re.MULTILINE)
        switch = "bin/switch-to-configuration"
        self.assertRegex(f"/nix/var/nix/profiles/system/{switch} switch", pattern)
        for other in (f"/nix/var/nix/profiles/system/{switch} boot", f"/run/current-system/{switch} switch",
                      f"{OLD}/{switch} switch", "bash -s -- /nix/store/old", f"pkill -f {pattern}"):
            with self.subTest(other=other):
                self.assertNotRegex(other, pattern)

    def test_an_unreadable_state_is_reported(self):
        result, _, current, text = self.run_deploy("roll", "sick-state")
        self.assertNotEqual(result, 0)
        self.assertEqual(current, OLD)
        self.assertIn("Untaint", text)

    def test_a_dead_host_is_reported(self):
        result, _, _, text = self.run_deploy("roll", "dead")
        self.assertNotEqual(result, 0)
        self.assertIn("needs a person", text)


if __name__ == "__main__":
    unittest.main()
