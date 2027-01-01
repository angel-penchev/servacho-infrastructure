# NixOS updates

The hosts get security updates without a person. Three parts do this:

| Part | When | What it does |
|---|---|---|
| Dependabot, `.github/dependabot.yml` | Weekly | Opens a pull request that moves `nixpkgsNext` in `nixos/flake.lock` |
| [Update the NixOS hosts](../.github/workflows/nixos-update.yaml) | Each night | Checks, builds, merges and deploys that pull request |
| [Check the age of NixOS](../.github/workflows/nixpkgs-age.yaml) | Mondays | Fails when a nixpkgs branch in the lock is older than 21 days, or has less than 30 days of support left |

[hosts.json](../scripts/nixos-update/hosts.json) names the hosts that this
covers, in the order of the deploy. An update that changes any other system
stops before the merge. A host that is not in the file gets its updates only
from a pull request that a person merges.

## The three-day wait

A revision must be at least three days old, so that others can find a bad
release first. The age counts from the time that NixOS published the revision
on the release branch. GitHub records that time. A commit date proves nothing,
because its author writes it. Dependabot waits, and
[select_update.py](../scripts/nixos-update/select_update.py) checks the age
again. The updater of the management runners waits for three days too
([management-plane-nixos.md](management-plane-nixos.md#automatic-runner-updates)).

The wait also delays urgent fixes. To deploy one immediately, open a pull
request that moves the lock, and merge it:

```bash
cd nixos && nix flake update nixpkgsNext
```

## What a night does

1. The run stops if it is not between 01:00 and 06:00 in Sofia, or if an issue
   with the label `nixos-update` is open. GitHub starts scheduled runs hours
   late, so one night can pass without a run.
2. It checks the pull request. Dependabot must be its author and must sign its
   one commit. Only the revision of one NixOS release branch can change.
3. GitHub's machines build each changed system. They get no secrets.
4. The root plane checks that each host is healthy and not in use, and that the
   OpenTofu plan only switches these hosts. If players are on the Minecraft
   server, the night ends here.
5. It merges the pull request.
6. For each host, one after the other, it does these steps:
   1. It makes the Proxmox snapshot `nixos_update`. This replaces the snapshot
      of the last update.
   2. It deploys the system and checks the host.
   3. If the kernel or the initrd changed, it restarts the host and checks it
      again.

A restart of the Minecraft VM takes the game offline for about 25 seconds.

## When an update fails

The host goes back to its previous system and restarts. The hosts after it in
the list are not touched. An issue with the label `nixos-update` opens, and
the updates stop until someone closes it.

1. Read the run that the issue names.
2. If the host did not come back, select the previous generation in its GRUB
   menu, in the Proxmox console.
3. If the host still does not start, go back to the snapshot. **This loses all
   data that the host wrote after the snapshot.** On the Proxmox host:

   ```bash
   qm rollback <vmid> nixos_update && qm start <vmid>
   ```

4. Do not merge another pull request before the cause is known. `main` already
   has the new revision, so the next apply deploys it to each host that the
   run did not reach.
5. Close the issue. The host that went back stays on its previous system until
   the next update, because the OpenTofu state already names the new one.

## Adding a host

The host must use `nixpkgsNext`. In one pull request:

1. Add it to `hosts.json`, with its OpenTofu module, address and VM id.
2. Write `scripts/nixos-update/hosts/<name>.sh`. `busy` succeeds when a
   restart would disturb someone. `healthy` succeeds when the service does its
   work, not only when its unit runs.
3. Add the host's public SSH key to `known_hosts` in the same directory. Check
   the key in the VM's console.

The management planes cannot join yet. The root plane runs the deploy, so it
cannot restart itself in the middle of a run. OpenBao is also sealed after a
restart.

## A new NixOS release

Dependabot ignores the next release, because a release can change data with no
way back. The Monday check fails 30 days before the support of the current
release ends. Then move the hosts one at a time, each in its own pull request.

## Trying a change to the workflow

Start **Update the NixOS hosts** by hand on `main` and keep **dry_run**
selected. It does steps 2 to 4 at any time of day. Without an open pull request
from Dependabot, it stops after step 1.
