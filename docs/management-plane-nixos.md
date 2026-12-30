# Management plane: NixOS deployed by OpenTofu

The management VM's operating system is part of the same OpenTofu run as its
VM. `tofu/root-plane/` builds
`nixosConfigurations.servacho-management-plane` from `nixos/`, and when the
built system differs from the one it last deployed, copies it to the VM over
SSH and switches to it. The build happens at plan time, so a pull request's
plan shows whether merging it would change the machine.

Two files the host needs are not in git and cannot be, until you put them
there. Until both are committed the flake refuses to evaluate this host and
says which one is missing.

## One-time bootstrap

Everything below runs on the management VM, as root, from a checkout of this
repository.

1. **Commit the hardware description.** `nixos-generate-config` wrote it at
   install time; it holds the root filesystem's UUID, which nothing else can
   supply.

   ```sh
   cp /etc/nixos/hardware-configuration.nix nixos/hosts/servacho-managment-plane/
   ```

2. **Create the deploy key.** Its public half goes into the repository and
   into root's authorized keys through the NixOS configuration; the private
   half goes into OpenBao, where the runner reads it as a Vault data source.

   ```sh
   ssh-keygen -t ed25519 -N "" -C "servacho-infrastructure deploy" -f /root/deploy-key
   cp /root/deploy-key.pub nixos/hosts/servacho-managment-plane/deploy-key.pub
   BAO_ADDR=http://127.0.0.1:8200 bao kv put secret/management-plane/ssh private_key=@/root/deploy-key
   shred -u /root/deploy-key
   ```

   If the runner token of [openbao-bootstrap.md](openbao-bootstrap.md) is in
   use rather than the root token, its policy needs `read` on
   `secret/data/management-plane/ssh` as well.

3. **Switch by hand once.** The running system predates the flake: it has no
   deploy key, its runner lacks `jq` and `ssh`, and its `nix.conf` does not
   enable flakes. The first switch has to come from a shell on the machine.

   ```sh
   git add nixos/hosts/servacho-managment-plane
   nixos-rebuild switch --flake ./nixos#servacho-management-plane \
     --extra-experimental-features "nix-command flakes"
   ```

   This also moves the host from its channel to the flake's pinned nixpkgs
   (26.05), which upgrades OpenTofu, OpenBao and the runner in one step.
   OpenBao comes back sealed after its restart; the workflows' auto-unseal step
   handles that on their next run.

4. **Commit and push** the two files. From the next merge on, the runner
   deploys every change under `nixos/` that touches this host.

## How a deployment behaves

- The runner builds the closure as its own service user, through the Nix
  daemon, and `nix copy` to the machine it runs on finds everything present.
- The switch restarts every changed unit except the runner's own, which is
  excluded in the configuration so the job that runs the switch survives. A new
  runner version takes effect at the next reboot or `systemctl restart
  github-runner-management-runner`.
- The switch runs over SSH to loopback, which no SSH source list closes.
  The host sets `servacho.ssh.sources = "any"`, and a list there needs no
  entry for the runner.
- If OpenBao's unit changes, the switch restarts it and it comes back sealed.
  Nothing in the same run needs it after plan time; the next run unseals it.
- A configuration that cannot activate leaves the previous generation
  selectable in GRUB, as any NixOS switch does. Restoring the VM from a Proxmox
  backup is the fallback for a machine that no longer boots.

## Automatic runner updates

[Update management runners](../.github/workflows/runner-update.yaml) starts
at 03:23 UTC each day. To check for an update by hand, run the workflow on
`main`. Keep **dry_run** selected to test without a pull request or a deploy.

GitHub can stop sending jobs to old runners. The NixOS module disables the
runner's own updater. The host's Nixpkgs revision can also have an unsupported
runner. Thus GitHub-hosted Linux checks the separate `runnerPkgs` input
against the published releases of `actions/runner`. It checks `nixos-26.11`,
`nixos-unstable` and `nixpkgs-unstable` and selects the newest published
runner. It keeps the host packages at their existing revision.

The updater checks that only the three management systems change. On each
plane, only `github-runner-management-runner.service` can change. The updater
fetches the package from the Nix binary cache and runs `Runner.Listener
--version`. It opens a pull request only for a newer version.

The repository setting **Allow GitHub Actions to create and approve pull
requests** must stay on. The workflow never submits a review. Only the
publish job needs permission to write pull requests. The job starts from a
clean checkout. It reconstructs the two files from the Nixpkgs revision and
lock data. Each branch name includes the version, base commit and tested Git
tree. A new Nixpkgs revision gets its own branch even if the runner version
stays the same.

A pull request from `GITHUB_TOKEN` can need approval to start other workflows.
The updater runs the commit, skills, pin and plan checks itself. In the
`tofu-state` queue, the root plane saves the plan locally. Only the three
`null_resource.nixos-rebuild` replacements with the tested old and new Nix
store paths can pass on the first attempt. The updater checks the pull
request, its reviews and the tested tree. It stops if branch protection
requires a manual merge.

The updater records a pending **Management runner apply** status. It can
only fast-forward `main` to a direct child of the tested base. Git checks the
base again when the push arrives. A push with the workflow token does not
start the normal apply. The same job checks the new head, applies the saved
file and records success on that commit.
Never attach a plan or its JSON to an issue. Both can contain secrets.

### Activation and recovery

Each plane takes one job per registration. The apply finishes on the old
root runner. Each tenant takes its next scheduled job, then registers with
the new package. No timer stops a busy service.

[Verify management runners](../.github/workflows/runner-verify.yaml) checks
the three live processes at 08:43 UTC. On each tenant, the same executable
must also have completed a job successfully in the last 24 hours. The root
plane uses the existing deployment key. It checks the tenants' SSH host keys against
[known_hosts](../scripts/runner-update/known_hosts). After a reinstall,
check the new public key in the VM console before you update that file.

- If the hosted check reports a packaging delay, compare the
  [GitHub releases](https://github.com/actions/runner/releases) with the
  Nixpkgs package. The check fails after seven days without a newer package.
  A later release does not reset that period. The check also reports an
  incomplete apply or no successful verification of the current pin in
  seven days. Use GitHub Actions failure notifications for these alerts.
- If the branch or base changed, inspect the pull request. The updater
  refuses to overwrite a different tree or reopen a closed pull request.
  Rerun a failed job only after you know why it stopped. To stop the
  automation, disable **Update management runners** and check for a run
  already in progress.
- If the apply failed after the merge, examine the failure. If `main` still
  points to that commit, use **Re-run failed jobs** on the original run.
  Only that run can resume its pending apply. It checks a fresh plan
  against the same tested paths. A plane already at its target must have
  no changes unless OpenTofu marked the switch as tainted. In that case,
  the retry can repeat the switch to the same target only.
  If a resource is missing or `main` moved, stop and review
  a new plan before a manual deploy. A normal apply can affect other
  resources.
- If a listener stays old, check the runner in the repository's Actions
  settings. Let a busy runner finish. On an idle plane, restart
  `github-runner-management-runner.service` and run **Verify management
  runners**. If the root runner cannot take jobs, use the manual NixOS
  switch above. The hosted check can still report the failure.
- If **Watch the runner queue** fails, a job waits and no other job uses the
  root runner. The check runs each hour on a GitHub-hosted runner.
  1. Read [githubstatus.com](https://www.githubstatus.com), and its history
     for that day. A resolved incident can still affect one repository.
  2. Read the unit's journal. If the last line is `Listening for Jobs`, the
     runner is healthy and GitHub does not send it the job.
  3. If the unit failed or the runner is offline, restart
     `github-runner-management-runner.service`. The new registration
     replaces the old one.
  4. Cancel the waiting run, then start it again.
