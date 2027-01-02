# NixOS updates

The hosts get security updates without a person. Three parts do this:

| Part | When | What it does |
|---|---|---|
| Dependabot, `.github/dependabot.yml` | Weekly | Opens a pull request that moves `nixpkgsNext` in `nixos/flake.lock` |
| [Update the NixOS hosts](../.github/workflows/nixos-update.yaml) | Each night | Checks, builds, merges and deploys that pull request |
| [Check the age of NixOS](../.github/workflows/nixpkgs-age.yaml) | Mondays | Fails when a nixpkgs branch in the lock is older than 21 days, or has less than 30 days of support left. It has one result for each branch. `nixpkgs` stays red until no host uses 26.05 |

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

The wait has one limit. NixOS repairs a bad release with a newer commit, and
nothing tells the workflow that the older one was bad. To stop an update, close
Dependabot's pull request.

The wait also delays urgent fixes. To deploy one immediately, open a pull
request that moves the lock, and merge it:

```bash
cd nixos && nix flake update nixpkgsNext
```

## What a night does

1. The run stops if it is not between 01:00 and 06:00 in Sofia, or if an issue
   with the label `nixos-update` is open. GitHub starts scheduled runs hours
   late, so some nights pass without a run.
2. It checks the pull request. Dependabot must be its author, and GitHub must
   have signed its one commit. Only the revision of one NixOS release branch
   can change. Reviews do not count, because anybody can review a public pull
   request.
3. GitHub's machines build each changed system. They get no secrets.
4. The root plane checks that each host is healthy and that the OpenTofu plan
   only switches these hosts. It makes a Proxmox snapshot of each host, and
   removes the one of the last update.
5. The night ends here if it is later than 06:00, if someone plays on the
   Minecraft server, if a student uses os-tues, or if a backup or a certificate
   order runs on a host.
6. It makes the checked merge the new `main`. If `main` moved, the night ends
   here.
7. For each host, one after the other, it waits up to 30 minutes while the host
   is in use. Then it deploys the system and checks the host. If the kernel or
   the initrd changed, it restarts the host and checks it again. This step does
   not stop at 06:00. If hosts are in use, it can end about two hours later.

A restart of the Minecraft VM takes the game offline for about 25 seconds. A
restart of the Vaultwarden VM takes as long. The Bitwarden clients keep a copy of
the vault, so they can still read it. A restart of the ingress VM takes every
tenant's site offline for as long ([ingress.md](ingress.md)).

To hold the updates, for example during an event, open an issue with the label
`nixos-update`. Close it to start them again.

A failure before step 6 changes no host. The run is red, and the next run tries
again. One host that is busy or not healthy stops the updates of all hosts.

## When an update fails

After step 6, a failure opens an issue with the label `nixos-update`. The
updates stop until someone closes it. An issue also opens if step 2 refuses the
pull request. Then nothing changed.

The host that failed goes back to its previous system and restarts. Vaultwarden
stays on the new system if the previous one cannot read its database
([vaultwarden.md](vaultwarden.md#updates)). The hosts after it in the list are
not touched. `main` already has the new revision, so
**the next apply deploys it to each host that the run did not reach**, without a
health check or a restart. Until step 5 below, merge nothing else.

1. Read the run that the issue names. Do not run its failed jobs again, because
   they cannot continue a deploy.
2. If the host does not answer, restart it with `qm reset <vmid>` on the
   Proxmox host. In its console, select the previous generation in the GRUB
   menu. This choice is for one start only. To keep it, run this as root on the
   host:

   ```bash
   old=$(readlink /run/current-system)
   nix-env -p /nix/var/nix/profiles/system --set "$old"
   "$old/bin/switch-to-configuration" boot
   ```

3. If the host still does not start, go back to the snapshot. **This loses all
   data that the host wrote after the snapshot.** `qm listsnapshot <vmid>` gives
   the name:

   ```bash
   qm rollback <vmid> nixos_update_<time> && qm start <vmid>
   ```

4. If the revision is bad, revert the merge in a pull request. The plan shows
   each host that changes. Without the revert, each later change to a host's
   configuration deploys the bad revision to it again. If Vaultwarden already
   runs the revision, read [vaultwarden.md](vaultwarden.md#updates) first. Its
   previous version can refuse to start. Then prefer a newer, good revision to a
   revert.
5. If the revision is good and the run did not reach the host, make a snapshot,
   start **OpenTofu Apply** on `main`, then restart the host.
6. Close the issue.

## Adding a host

The host must use `nixpkgsNext`. In one pull request:

1. Add it to `hosts.json`, with its OpenTofu module, address, Proxmox node and
   VM id. A host that can be busy comes first, because after the merge the run
   waits only 30 minutes for it.
2. Write `scripts/nixos-update/hosts/<name>.sh`. `busy` succeeds when a
   restart would disturb someone. `healthy` succeeds when the service does its
   work, not only when its unit runs.
3. Add the host's public SSH key to `known_hosts` in the same directory. Check
   the key in the VM's console.

Going back to the previous system keeps the data that the new version changed.
Do not add a host whose service changes its data at start in a way that the
previous version cannot read, unless the host makes this safe. Vaultwarden does
so: the script of the host has a function `can_return`, and its service refuses
to start with data that it does not know
([vaultwarden.md](vaultwarden.md#updates)).

A new or reinstalled VM has a new SSH key. Replace its line in `known_hosts`, or
the updates of all hosts stop.

The management planes cannot join yet. The root plane runs the deploy, so it
cannot restart itself in the middle of a run. OpenBao is also sealed after a
restart.

## A new NixOS release

Dependabot ignores the next release, because a release can change data with no
way back. The Monday check fails 30 days before the support of the current
release ends. Then move the hosts one at a time, each in its own pull request.

## Trying a change to the workflow

Start **Update the NixOS hosts** by hand on `main` and keep **dry_run**
selected. It does steps 2 to 5 at any time of day, and it makes the snapshots. Without an
open pull request from Dependabot, it stops after step 1.
