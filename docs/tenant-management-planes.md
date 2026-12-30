# Tenant management planes

Every tenant pool gets its own management plane: a VM in the pool, on the
tenant's VLAN, holding that tenant's OpenTofu state, its OpenBao and, once the
tenant has an infrastructure repository, the runner that applies it. A tenant
pipeline then cannot read another tenant's state or secrets, because they are
on a machine it cannot reach. This is Phase 5 of [guide.md](guide.md), done
the way this repository now works: a NixOS module shared with the root plane,
an installer ISO OpenTofu boots each VM from, nixos-anywhere to install the
host onto its disk, and the host switched to in place by later runs.

## Addresses

A management plane takes `.15` of its VLAN. VM ids follow the rule from Phase
7 of the guide: the VLAN followed by the zero-padded last octet.

| Host | Pool | VLAN | Address | VM id | Status |
|---|---|---|---|---|---|
| `servacho-management-plane` (root) | — | 5 (`192.168.5.0/24`) | `192.168.5.15` | 5015 | running; moved from `.11` / 5011 on 2026-10-02 ([management-plane-move.md](management-plane-move.md)) |
| `qoax-community-management-plane` | `pool-qoax-community` | 10 (`192.168.10.0/23`) | `192.168.10.15` | 10015 | running; brought up on 2026-10-04 (#47) |
| `sugaming-management-plane` | `pool-sugaming` | 13 (`192.168.13.0/24`) | `192.168.13.15` | 13015 | running; brought up on 2026-11-09 (#102); replaces FMI{Codes}' plane (VM 12015, `192.168.12.15`), removed the same day |

Addresses inside an organisation's VLAN other than its plane's are that
organisation's to allocate, in its own infrastructure repository (Qoax
Community's are in qoax-community/qoax-infrastructure).

Each organisation's VLAN is in a UniFi firewall zone of its own (`Qoax`,
`SUGAMING`). The gateway blocks it from every other network, except for the
flows in [tenant-zones.md](tenant-zones.md): the root plane's SSH to it, its
plane's access to the Proxmox API, and the admins' SSH. A new
organisation's VLAN gets a zone of its own in `tofu/unifi/tenants.tf` and an
entry in `local.tenant_zones` there, which gives it the same policies.
Otherwise the VLAN stays in Internal, open to every other Internal network.
Before its servers can go behind the ingress, the VLAN also needs an entry
in `ingress_routed_networks` and in `ingress_zone_ids` in
`tofu/unifi/ingress.tf`, and its plane's reservation in
`ingress_not_servers`.

## Who owns what

| | servacho-infrastructure (this repository) | The organisation's repository |
|---|---|---|
| Pool, Proxmox user and token, VLAN | ✓ | |
| The plane's VM, install, host configuration, OpenBao bootstrap | ✓ | |
| What the plane's runner applies: VMs, clusters and services in the pool | | ✓ |
| Secrets for that, in the plane's OpenBao | the Proxmox token and the plane's deploy key | everything else |

### What an organisation's token can do

`tofu/organisation/main.tf` gives each organisation's OpenTofu user exactly
what creating VMs in its pool takes, each right on one path:

| Path | Role (`tofu/roles.tf`) | For |
|---|---|---|
| `/pool/pool-<id>` | `TofuProvisioner` | the VMs in the pool: create, configure (CD-ROM included), power, read the guest agent |
| `/storage/local-lvm` | `TofuDisks` | their disks |
| `/storage/iso-<id>` | `TofuIsos` | its own ISO storage: upload and delete its installer |
| `/sdn/zones/localnetwork/vmbr0/<vlan>` | `TofuNetwork` | a network card on its own VLANs (`vlan`, and `extra_vlans` if set), and no other |

Qoax also has VLAN 12, Qoax Public Servers, in the Dmz zone, for
its hosts that take a port forward. Proxmox cannot stop one VM from having a
card on both of its VLANs, which would join Dmz to the Qoax zone past the gateway.
Qoax's VMs come from infrastructure-reusables' `nixos-vm`, which gives a VM
one card. qoax-infrastructure has to check that no VM gets two
(qoax-community/qoax-infrastructure#46).

`iso-<id>` is a directory storage at `/var/lib/organisation-isos/<id>` for ISO
images only, created through the Proxmox API by
`scripts/organisation-iso-storage.sh` (the pinned provider has no storage
resource). Keeping each organisation's installer in a storage of its own lets
it replace the installer in its own state, moving its VMs onto the new one
before the old one is deleted, without a right to delete anything on the
shared `local`. Changing a storage's definition needs `Datastore.Allocate` on
`/storage` itself, which no organisation has.

The plane stays here because something has to create it before the
organisation's OpenTofu can run, and because its host configuration carries the
root plane's deploy key and the runner registration: an organisation that could
change it could also lock the root plane out. The organisation chooses only the
runner's repository and labels, set in its host file here.

The NixOS and OpenTofu modules both sides use are in
[infrastructure-reusables](https://github.com/angel-penchev/infrastructure-reusables):
an organisation's repository installs its own VMs with the same `nixos-vm`
module this repository installs the planes with.

## What is where

| Piece | Path |
|---|---|
| The module every plane is made of | infrastructure-reusables' `nixosModules.management-plane` |
| The VM's hardware and disk layout (disko), in place of a generated file | infrastructure-reusables' `nixosModules.proxmox-guest` |
| The installer every plane starts from | `nixos/images/installer.nix`, built as `installer-iso` |
| The tenant hosts | `nixos/hosts/qoax-community-management-plane/`, `nixos/hosts/sugaming-management-plane.nix` |
| The VMs, their install, deploy and OpenBao bootstrap | `tofu/organisation/plane.tf`, with infrastructure-reusables' `installer-iso` and `nixos-vm` |
| Who may open SSH connections to a plane | `servacho.ssh.sources` in the host file, checked through `servacho.ssh.requiredSources` (`nixos/flake.nix`) |
| The OpenBao bootstrap and the unseal after a reboot | `scripts/tenant-plane-openbao.sh`, `.github/actions/unseal-tenant-planes`, `.github/workflows/tenant-planes-unseal.yaml` |
| The runner's registration | `scripts/tenant-plane-runner.sh`, `tofu/organisation/plane.tf` |
| The organisation's rights outside its pool, its ISO storage, the plane's deploy key | `tofu/organisation/main.tf`, `tofu/organisation/plane.tf`, `tofu/roles.tf`, `scripts/organisation-iso-storage.sh` |

A tenant host differs from the root plane in three ways, all visible in its
file: it imports the VM hardware and disk layout instead of a generated
`hardware-configuration.nix`, it takes a static address through the module's
`network` option (systemd-networkd, matched by interface type, so the device
name does not matter), and its runner is off until the tenant's repository
exists.

Both tenant hosts set `servacho.ssh.sources = "any"`, so sshd is open to
every source. The root plane deploys each plane and unseals its OpenBao over
SSH from `192.168.5.15`. A source list in place of `"any"` must keep that
address. `servacho.ssh.requiredSources`, set in `nixos/flake.nix`, stops the
evaluation if it does not. `nixos/admin-sources.nix` holds the
administrators' networks for such a list.

## Bringing a plane up

Nothing is run by hand on Proxmox or on the plane. The planes are on while
`management_planes_enabled` in `tofu/organisations.tf` is true; a new
organisation's plane is a `plane` block in its module there, a host file
under `nixos/hosts/` and its VLAN in UniFi, with DHCP for the installer above
the static addresses (from `.100`). The plan shows the installer upload, and
for each plane the VM, the install, the deploy and the OpenBao bootstrap. On
apply, from the root plane:

1. **The installer.** `nixos/images/installer.nix` is built as
   `installer-iso` and uploaded to the `local` storage through the Proxmox API.
   Only an ISO can go that way at the pinned provider; a disk image or a backup
   would need SSH to the node, which is why there is no VM template. A plan
   only evaluates the ISO's store path, which changes with anything that goes
   into it: the locked nixpkgs, the deploy key, `installer.nix`, a new
   infrastructure-reusables release. Each new one is built at apply and
   uploaded as `servacho-installer-<hash>.iso`; the planes are moved onto it,
   then the previous one is deleted. The ISO holds the minimal NixOS
   installer, the QEMU guest agent, and SSH for root with the deploy key's
   public half; no secrets and no host configuration.
2. **The VM.** Each plane is created in its pool and VLAN with an empty
   32 GiB disk first in the boot order, so SeaBIOS falls through to the
   installer. The installer takes a DHCP address, its guest agent starts only
   once it has one, and the VM resource waits for the agent.
3. **The install.** nixos-anywhere connects to that address with the root
   plane's deploy key, partitions the disk with the host's disko layout,
   installs the host configuration and reboots. The plane comes up from its
   disk on its static `.15` address. This happens once per VM OpenTofu
   creates: a VM it replaces installs again, and a VM restored from a backup
   under the same id is left alone (`tofu apply -replace` on the plane's
   `terraform_data.installation` reinstalls one on purpose).
4. **The deploy.** As for the root plane: from then on a change to a tenant
   host under `nixos/` shows in a plan and reaches the VM on merge.
5. **OpenBao.** `scripts/tenant-plane-openbao.sh bootstrap` initialises the
   plane's OpenBao (5 key shares, threshold 3), stores the unseal keys, the
   root token and the plane's address in the **root** OpenBao at
   `secret/management-planes/<tenant>` before it uses them, unseals it, enables
   `secret/` and copies the tenant's Proxmox token from the root OpenBao's
   `secret/proxmox/<tenant>_token` to the plane's `secret/proxmox`. The
   tenant's pipeline provisions with that token and never sees the root one.
   It also copies the plane's deploy key (below) from the root OpenBao's
   `secret/deploy-keys/<tenant>` to the plane's `secret/deploy-key`. The
   bootstrap runs again when either changes, so the plane's copies follow a
   rotation.

**The plane's UniFi client** is one step by hand. After the first apply, the
plane shows in UniFi under the hostname `nixos`. Give it the host's name and
its `.15` as a fixed IP on the controller, and log the change in
`docs/unifi-browser-changes.md`. Then declare it in `tofu/unifi/clients.tf`
and import it by MAC. The fixed IP is outside the DHCP pool, so it only
records the address.

**The plane's deploy key** is what the plane installs and deploys its
organisation's VMs with: an ED25519 key OpenTofu generates for each plane
(`tls_private_key` in `tofu/organisation/plane.tf`), kept in the root state and
the root OpenBao and copied to the plane. Its public half is the root output
`organisation_deploy_keys`, printed at the end of every apply; the
organisation commits it to its repository, for its installer and its hosts.
Replacing the `tls_private_key` rotates it.

After a reboot a plane's OpenBao is sealed, like the root plane's. Every
apply, and `tenant-planes-unseal.yaml` every 30 minutes from `main`, unseals
the root OpenBao and then every plane recorded under
`secret/management-planes`. Pull request plans do not: they never need a
tenant plane, and the script would run from the pull request's branch with the
root token.

The unseal step tries every plane. Then it fails if a plane did not answer,
stays sealed, or has an unreadable record in the root OpenBao. Each such plane
is an error in the run. In `tenant-planes-unseal.yaml` the run goes red.
While a plane is down or sealed, its organisation's pipeline cannot read its
secrets, so this must not stay quiet. In an apply the step has
`continue-on-error`, so the apply goes on.

The root plane holds every plane's unseal keys and root token. Tenants still
cannot read each other's secrets, since each pipeline runs on its own plane;
the root plane already created their Proxmox tokens, so this adds no trust it
did not have.

**The runner** is set up in the plane's host file
(`servacho.managementPlane.runner`: `enable`, `url`, `labels`) and registered
by the root plane. A runner needs a registration token once: it registers on
its first start and keeps its own credentials from then on, and until then
infrastructure-reusables keeps its unit from starting, so the deploy that
enables it does not fail. After that deploy, `scripts/tenant-plane-runner.sh`
(`terraform_data.runner` in `tofu/organisation/plane.tf`) mints a
registration token, valid for an hour, with the organisation's GitHub token
from the root OpenBao, puts it in the runner's token file on the plane and
waits for the runner to register. The GitHub token never reaches the plane. It
runs again for a new installation or a different repository, and leaves a
runner that has registered with its repository alone.

The GitHub token is the one thing put in by hand, once per organisation:

1. A fine-grained personal access token, resource owner the organisation,
   access to the one repository (`qoax-community/qoax-infrastructure`), with
   the repository permission **Administration: Read and write**, which is what
   creating a runner registration token takes. An organisation-level runner
   would need **Self-hosted runners: Read and write** on the organisation.
2. In the root OpenBao, at `secret/github/runners/<organisation id>`, key
   `token`:

   ```bash
   bao kv put -mount=secret github/runners/qoax-community token=-
   ```

   (`-` reads it from stdin, so it stays out of the shell history.)

Without it the apply fails at `terraform_data.runner` with a message saying
where it goes. When the token expires, nothing breaks until a runner has to
register again.

**An ephemeral runner** (`runner.ephemeral = true`, as on the Qoax
plane) takes one job per registration: afterwards it de-registers, its state
and work directories are wiped and it registers again, so no job meets what an
earlier one left behind. A one-hour registration token can't do that, so its
token file holds a fine-grained PAT of its own, made like the one above,
placed by hand and readable only by root (jobs can't read it):

```bash
ssh -t root@192.168.10.15 'read -rsp "token: " t && printf %s "$t" | install -m 600 /dev/stdin /var/lib/github-runner/.token; unset t; echo'
```

`scripts/tenant-plane-runner.sh` then never writes the file. It only checks
that a PAT is there, and fails the apply if not. Place the PAT before an
ephemeral runner's first start, so after a reinstall too, and again before it
expires: with an expired PAT the runner can't register and jobs queue. The
runner doesn't restart when its configuration changes, so after the deploy
that turns ephemeral mode on, restart it once from outside a job
(`systemctl restart github-runner-<name>`). The new registration replaces the
old one, because each plane sets `replace = true`.

## Removing an organisation

1. The organisation destroys its own VMs from its own repository first.
   Proxmox does not delete a pool that still holds VMs, and the next step
   removes the organisation's plane, its state and its token.
2. In one change: set `count = 0` on its module in `tofu/organisations.tf`,
   take the module out of `organisation_deploy_keys`, remove its host from
   `nixos/hosts/` and `nixos/flake.nix` (`nixosConfigurations` and `checks`),
   and remove its plane's UniFi client reservation. The apply destroys the
   plane, the pool, the user, the token and the ISO storage. The module must
   still be in the configuration, or `iso_storage`'s destroy step does not
   run and the storage definition stays on the node.
3. Once `tofu state list` shows nothing under the module, delete the module
   block in a later change.
4. Right after the apply, delete the plane's record in the root OpenBao.
   Until then the unseal job connects to the old address every 30 minutes
   and fails.
   The root OpenBao listens only on the root plane's loopback. Log in there
   as `servacho-managment-plane`, with a key that its host file authorises
   (today `nixos/keys/servacho.pub`). Root's declared key is the deploy key.
   Then log in to OpenBao with the root token, which can delete under
   `secret/metadata`:

   ```bash
   ssh servacho-managment-plane@192.168.5.15
   export BAO_ADDR=http://127.0.0.1:8200 && bao login
   bao kv metadata delete -mount=secret management-planes/<id>
   ```

   The apply only soft-deletes the token copy and the deploy key. Delete
   their metadata the same way: `proxmox/<id>_token`, with each `-` in the id
   written as `_`, and `deploy-keys/<id>`. Delete `github/runners/<id>` if it
   exists. Then remove the token that `bao login` stored in your home
   directory:

   ```bash
   rm ~/.vault-token
   ```

   Do not use `bao token revoke -self` for this. With the root token, it
   revokes the token that CI uses.
5. On the node, remove `/var/lib/organisation-isos/<id>` by hand. The destroy
   removes only the storage definition.
6. In UniFi, look for a record of the old plane's MAC. The apply forgets the
   client while the VM can still run. The controller can then make a new,
   unnamed record for the MAC. Once the VM is gone, forget that record
   (Client Devices → the client → Forget). Check later that it stays gone.

## Still open

- **Unsealing without a workflow run.** A plane that reboots stays sealed
  for up to 30 minutes, until the scheduled unseal. Transit auto-unseal keyed
  by the root OpenBao would remove the wait.
- **A listener on the tenant VLAN, with TLS**, for workloads that read
  secrets from the plane (Qoax's clusters). The module keeps OpenBao on
  loopback until that consumer exists.
- **Human access** through Google Workspace OIDC, Phase 6 of the guide.
