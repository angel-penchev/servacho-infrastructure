# minecraft: the owner's Minecraft server

`minecraft` is the NixOS VM that runs a Minecraft Java Edition server for the
owner and friends, at most 10 players at a time. The game is a survival world
at normal difficulty, with the mechanics of the unmodified game. The server
is [Fabric](https://fabricmc.net) with mods that make it faster. Players need
no mods. Every three hours, a consistent copy of the world goes to Cloudflare
R2.

Players connect to `mc.penchev.dev` with the game version in
`nixos/hosts/minecraft/pins.nix`. Only the players on the allow list can join
([Players](#players)).

| Piece | Where | Managed by |
|---|---|---|
| VM 4032 on Public Servers (VLAN 4, the `Dmz` zone), `192.168.4.32`. It has 4 cores, 6 GiB with no ballooning, and a 64 GiB disk, and is in no organisation's pool | `tofu/minecraft.tf`, with infrastructure-reusables' `nixos-vm` | tofu |
| The host: the server and its settings, the backup, the firewall, SSH | `nixos/hosts/minecraft/configuration.nix` | tofu, deployed in place |
| The game, the Fabric loader and the mods, each pinned by hash | `nixos/hosts/minecraft/pins.nix` | a pull request |
| The JDK | the `minecraftPkgs` input in `nixos/flake.nix` | a pull request |
| The VM's address, prefix and gateway, their one copy | `nixos/hosts/minecraft/vm.json`, which the host, `tofu/minecraft.tf` and `tofu/unifi/clients.tf` read | a pull request |
| The reservation of `192.168.4.32` | `unifi_client.minecraft`, `tofu/unifi/clients.tf` | the controller first, then tofu |
| TCP 25565 on both WANs to the VM | `unifi_port_forward.minecraft`, `tofu/unifi/port_forwards.tf` | the controller first, then tofu |
| `mc.penchev.dev`, which follows the active WAN | `tofu/dns/follows_wan.tf` ([dns.md](dns.md)) | tofu |
| The world, the allow list, the operators and the bans | `/var/lib/minecraft` on the VM | the server |
| The R2 keys and the restic password | `secret/minecraft` in the root OpenBao, and `/var/lib/secrets/minecraft/` on the VM ([Secrets](#secrets)) | by hand. tofu copies them at install only |
| The off-site backup | R2 bucket `penchev-minecraft-backup` | restic on the VM |

## The console

`minecraft-console` on the VM, as root, sends one command to the server. The
answer goes to the journal:

```bash
minecraft-console list
journalctl -u minecraft -n 20 -o cat
```

There is no RCON and no other remote console.

`server.properties` is written again at each start of the server, from
`configuration.nix`. A change made on the VM is lost.

## Players

The allow list is on the VM and in its backup. It is not in this repository,
because the repository is public.

```bash
minecraft-console whitelist add <name>
minecraft-console whitelist remove <name>
minecraft-console whitelist list
```

`<name>` is the player's Java Edition name. The server asks Mojang for the
player's UUID and stores it, so a later change of the name does not matter.
After `whitelist remove`, a player who is in the game is disconnected.

Nobody is an operator. The console can do all that an operator can.

## The world

To make terrain before players need it, use Chunky. New terrain is the
heaviest work that the server does. Chunky works while nobody plays:

```bash
minecraft-console chunky spawn
minecraft-console chunky radius 3000
minecraft-console chunky start
minecraft-console chunky progress
```

The radius is in blocks around the spawn point. After a restart of the
server, `minecraft-console chunky continue` starts the work again.

The server stops its clock 60 seconds after the last player leaves.

## The firewall

| Direction | What | From or to |
|---|---|---|
| In | TCP 25565 | Any IPv4 address. Each address can have 10 connections open, and can make 30 at once and then 30 each minute |
| In | TCP 22 | The root plane (`192.168.5.15`), which deploys the VM, and the networks in `nixos/admin-sources.nix` |
| Out | Any public address | DNS, NTP to `*.nixos.pool.ntp.org`, Mojang's services, R2 |
| Out | Private, link-local and multicast addresses | Refused by `servacho.egress` |

The server examines the allow list only after the login with Mojang. The
limits are there because each login attempt costs a thread and a request to
Mojang. To see them work: `nft list table inet minecraft`.

Traffic inside VLAN 4 does not pass the gateway. Thus the host's own rules
are the only barrier between it and its neighbours.

## Secrets

The root OpenBao holds three values at `secret/minecraft`:

| Key | On the VM |
|---|---|
| `r2_access_key_id` | `AWS_ACCESS_KEY_ID` in `/var/lib/secrets/minecraft/restic-env` |
| `r2_secret_access_key` | `AWS_SECRET_ACCESS_KEY` in the same file |
| `restic_password` | `/var/lib/secrets/minecraft/restic-password` |

They work as vaultwarden's do ([vaultwarden.md](vaultwarden.md#secrets)).
tofu writes them to the VM **at install only**. A change in OpenBao does not
reach the installed VM. To rotate one, do the steps in
[vaultwarden.md, "Rotating a secret"](vaultwarden.md#rotating-a-secret) with
`minecraft` in place of `vaultwarden` in each name and path. Never put a
secret value on a command line, and never reinstall the VM to change a
secret.

**Every plan reads `secret/minecraft`.** While it does not exist, every plan
of this repository fails.

### Making the secrets

Do this one time, before the first plan with `tofu/minecraft.tf`.

1. In Cloudflare, make the R2 bucket `penchev-minecraft-backup` in the
   jurisdiction European Union.
2. Make an R2 API token with the permission Object Read & Write, for that
   bucket only.
3. Connect to the root plane: `ssh servacho-managment-plane@192.168.5.15`,
   then `sudo -i`.
4. Sign in to OpenBao. It asks for the root token.

   ```bash
   export BAO_ADDR=http://127.0.0.1:8200 && bao login -no-print
   ```

5. Make the restic password and store it.

   ```bash
   head -c 32 /dev/urandom | base64 | tr -d '\n' | bao kv put -mount=secret -cas=0 minecraft restic_password=-
   ```

   `-cas=0` refuses to replace a secret that exists. The password of an
   existing repository is not replaceable.
6. Store the access key ID. `read` waits for it, and shows nothing as you
   paste.

   ```bash
   read -rs R2_ID && printf %s "$R2_ID" | bao kv patch -mount=secret minecraft r2_access_key_id=-; unset R2_ID
   ```

7. Store the secret access key the same way.

   ```bash
   read -rs R2_SECRET && printf %s "$R2_SECRET" | bao kv patch -mount=secret minecraft r2_secret_access_key=-; unset R2_SECRET
   ```

8. Define `bao_restic` (below) and make the repository: `bao_restic init`.
9. Remove the OpenBao token: `rm ~/.vault-token`.

### Running restic on the root plane

`bao_restic` runs restic with the values in OpenBao, which a new VM gets.
Sign in to OpenBao first, as above.

```bash
bao_restic() {
  AWS_ACCESS_KEY_ID=$(bao kv get -mount=secret -field=r2_access_key_id minecraft) \
  AWS_SECRET_ACCESS_KEY=$(bao kv get -mount=secret -field=r2_secret_access_key minecraft) \
  RESTIC_PASSWORD=$(bao kv get -mount=secret -field=restic_password minecraft) \
  nix shell nixpkgs#restic --command restic -o s3.region=auto \
    -r s3:https://f31a5f45e3acc00ea97cbb7a2d52368a.eu.r2.cloudflarestorage.com/penchev-minecraft-backup "$@"
}
```

## Backup

Two units make each backup:

1. `minecraft-stage.service` copies the world, the allow list, the operators
   and the bans to `/var/backup/minecraft`. For some seconds it turns off the
   server's saving, and it copies until nothing changes. Players can continue
   to play. If the server starts or stops during the copy, or a list is
   damaged, the copy fails. `stage.sh` gives the details.
2. `restic-backups-minecraft.service` sends the copy to R2 and removes old
   snapshots. If the copy fails, it does not run.

| What | When |
|---|---|
| `restic-backups-minecraft.timer` | Every three hours, at 20 to 30 minutes past the hour (UTC). A run that the VM missed while off starts at boot |
| `minecraft-backup-check.timer` | Monday 05:00 UTC. It reads a thirteenth of the repository, so all of it in 13 weeks |
| Snapshots kept | All of the last 14 days, then the newest of each day for 90 days, then the newest of each month for 2 years |

Settings, mods and logs are not in the backup. The settings and the mods are
in this repository.

`restic-minecraft` on the VM runs restic, as root, with the repository and
the keys of the backup:

```bash
restic-minecraft snapshots
journalctl -u minecraft-stage -u restic-backups-minecraft -n 50
systemctl list-timers 'restic-*' 'minecraft-*'
```

To make a snapshot now: `systemctl start restic-backups-minecraft.service`.
The start waits until the run ends, and it shows an error if the backup
fails. A start while another backup runs shows an error on both starts, but the
first backup continues. Look at `restic-minecraft snapshots`.

### Checking a restore

Do this check on the root plane, because it uses the values that a new VM
gets.

1. Sign in to OpenBao and define `bao_restic`
   ([above](#running-restic-on-the-root-plane)).
2. Run `bao_restic snapshots`. Note the id of the newest snapshot, and make
   sure that its time is the one you expect.
3. Restore it into a new directory:
   `dir=$(mktemp -d) && bao_restic restore <id>:/var/backup/minecraft --target "$dir" --verify`.
   It must end with no error.
4. Make sure that `$dir/world/level.dat`, `$dir/whitelist.json` and the
   `.mca` files in `$dir/world/dimensions/minecraft/overworld/region` exist.
5. Delete the copy and the OpenBao token: `rm -rf "$dir" ~/.vault-token`.

## Restoring

Use this on the same VM, or on a new VM after a reinstall. Do the steps as
root on the VM.

1. Stop the backups and the weekly check, then the server:

   ```bash
   systemctl stop restic-backups-minecraft.timer minecraft-backup-check.timer
   systemctl stop restic-backups-minecraft.service minecraft-stage.service minecraft-backup-check.service
   systemctl stop minecraft.service
   ```

2. Find the snapshot: `restic-minecraft snapshots`. If this step or step 3
   shows `repository is already locked`, run `restic-minecraft unlock`, which
   removes the lock of a restic that was killed. If the error stays, a different
   restic runs. Wait until it ends.
3. Restore it:
   `restic-minecraft restore <id>:/var/backup/minecraft --target /root/restore --delete --verify`.
   `--delete` removes the files of an earlier try. Without it, two worlds
   mix.
4. If the command shows an error, or `/root/restore/world/level.dat` does not
   exist, do step 3 with a different snapshot, or continue with step 7 to keep
   the current world.
5. Move the current world and lists out of the way:

   ```bash
   old=/root/before-restore-$(date +%s)
   mkdir "$old" && mv /var/lib/minecraft/world /var/lib/minecraft/*.json "$old"/
   ```

6. Move the restored files in:

   ```bash
   mv /root/restore/* /var/lib/minecraft/ && chown -R minecraft:minecraft /var/lib/minecraft
   ```

   This also brings back the allow list, the operators and the bans of that
   time. To keep the ones from before the restore, run this too. Do not run it
   on a new VM, because its lists are empty.

   ```bash
   cp "$old"/{whitelist,ops,banned-players,banned-ips}.json /var/lib/minecraft/
   ```

7. Start the server, the backups and the weekly check:
   `systemctl start minecraft.service restic-backups-minecraft.timer minecraft-backup-check.timer`.
8. Join the game and make sure that the world is the correct one. If it is
   not, start again from step 1 with a different snapshot.
9. Delete `/root/restore` and each `/root/before-restore-*`.

## Replacing the VM

The VM holds the only live copy of the world. A reinstall partitions the disk
again, so the world on it is gone.

**Rule: do not merge or apply a plan that replaces or destroys the VM until a
fresh restic snapshot exists and a restore from it is checked from the root
plane.**

`terraform_data.minecraft_reinstall_guard` in `tofu/minecraft.tf` makes such
a plan fail, as vaultwarden's guard does
([vaultwarden.md](vaultwarden.md#replacing-the-vm)). To replace the VM on
purpose:

1. Stop the backups and the server, as in step 1 of
   [Restoring](#restoring).
2. Make a snapshot: `systemctl start restic-backups-minecraft.service`.
3. Make sure that its time is after step 1. Check a restore from it
   ([above](#checking-a-restore)). Note its id.
4. In the pull request that replaces the VM, remove `prevent_destroy` from
   the guard, and give the id of the snapshot.
5. Apply. Then restore that snapshot on the new VM
   ([Restoring](#restoring)).
   If the new VM has a different MAC address, set the reservation to it, on
   the controller first and then in `tofu/unifi/clients.tf`.
6. Put `prevent_destroy` back in the next pull request.

## Updating

The game, the loader and the mods must fit each other. A player's game must
have the same version as the server. Thus update when a new version has a
stable release of each mod, and tell the players.

**An older version does not refuse a world that a newer version opened. It
starts, and it can destroy terrain and buildings.** Never only revert an
update, because the deploy starts the older server on the world. The way back
has this order:

1. Do steps 1 to 6 of [Restoring](#restoring) with the snapshot from before
   the update. Do not start the server.
2. Revert the pull request, merge it, and wait for the deploy. The deploy
   starts the older server on the restored world.
3. Do steps 7 to 9 of [Restoring](#restoring).

To update:

1. In `pins.nix`, change the server jar, the loader's class path and the
   mods. The comments there name the sources. Take each hash from the source,
   or from `nix store prefetch-file <url>`. For a mod, add
   `--hash-type sha512`.
2. If the game needs a newer Java, change it in `flake.nix`.
3. Before the merge, make a snapshot and note its id.
4. Merge. The deploy restarts the server, and players are disconnected
   without a warning.
5. Make sure that the log of this start has `Done (` and no error:
   `journalctl -u minecraft -n 100 -o cat`.

**The JDK gets no updates by itself.** Oracle publishes security updates each
January, April, July and October, and sometimes one between them. After each,
change the commit in the `minecraftPkgs` URL in `nixos/flake.nix` to the
newest one of the nixpkgs branch `nixos-26.11`. Then run
`nix flake update minecraftPkgs --flake ./nixos`. When that branch gets no
more updates, use the next release's branch.

## Known gaps

- **Nobody gets a message when a backup fails.** Look at
  `restic-minecraft snapshots` from time to time.
- **`minecraft-console stop` restarts the game,** because systemd starts the
  server again after each end. To stop it, use
  `systemctl stop minecraft.service`.
- **A deploy that changes the server's unit restarts the game** without a
  warning to the players. The world is saved first.
- **The name shows the home's address.** Someone can send more traffic to it
  than the line can carry, and the host cannot stop that.
- **The VM's R2 key can delete the backups,** because the VM removes old
  snapshots. Root on the VM can thus destroy the world and its backups.
- **One VM on one host.** It fails with the host, and a restore needs a new
  VM.
- **The memory limit.** The server uses about 4.1 GiB of its 5.2 GiB with no
  players. Nobody measured it with 10. If the kernel stops it at the limit,
  it starts again, and players lose the time since the last automatic save,
  at most about five minutes.
- **Items that move during a backup.** The server saves entities, such as a
  dropped item or a chest minecart, on their own when their chunk unloads. If
  that happens during the copy, a restore can lose or double such an item.
- **Every plan builds this host.** If the root plane's store does not have a
  pinned jar and its source does not answer, every plan of this repository
  fails. Try again later, or copy a jar that the VM has. Connect to the root
  plane with `ssh -A`, and without `sudo` run
  `nix copy --from ssh://root@192.168.4.32 <store path>`.
- **A deploy during a backup can fail** with only `minecraft-stage` failed. The
  server and the new system run. Run the deploy again.
