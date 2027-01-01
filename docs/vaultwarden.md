# vaultwarden: the owner's password vault

`vaultwarden` is the NixOS VM that holds the owner's personal password vault.
It runs [Vaultwarden](https://github.com/dani-garcia/vaultwarden), a server
for the Bitwarden clients, at `https://bitwarden.penchev.dev`. nginx on the VM
ends TLS. A nightly restic run copies a consistent backup to Cloudflare R2.

`bitwarden.penchev.dev` is an A record that follows the home's active WAN
([dns.md](dns.md)). The vault came here from the DigitalOcean droplet
`penchev`.

| Piece | Where | Managed by |
|---|---|---|
| VM 4021 on Public Servers (VLAN 4, the `Dmz` zone), `192.168.4.21`. It has 1 core, 1 GiB ballooning down to 512 MiB, and a 16 GiB disk, and is in no organisation's pool | `tofu/vaultwarden.tf`, with infrastructure-reusables' `nixos-vm` | tofu |
| The host: Vaultwarden, nginx, ACME, restic, the firewall, SSH | `nixos/hosts/vaultwarden/configuration.nix` | tofu, deployed in place |
| The VM's address, prefix and gateway, their one copy | `nixos/hosts/vaultwarden/vm.json`, which the host and `tofu/vaultwarden.tf` read | a pull request |
| The route from the internet's 80 and 443 | the `vaultwarden` tenant in `nixos/hosts/ingress/tenants.json` ([ingress.md](ingress.md)) | a pull request |
| The vault: the database, attachments, sends and the RSA key that signs the clients' tokens | `/var/lib/vaultwarden` on the VM | Vaultwarden |
| The TLS certificate and the ACME account | `/var/lib/acme` on the VM | NixOS's `security.acme` |
| The R2 keys and the restic password | `secret/vaultwarden` in the root OpenBao, and `/var/lib/secrets/vaultwarden/` on the VM ([Secrets](#secrets)) | by hand. tofu copies them at install only |
| The off-site backup | R2 bucket `penchev-vaultwarden-backup`, restic repository `98c7059ba7` | restic on the VM |
| `bitwarden.penchev.dev`, an A record with a TTL of 60 s | `tofu/dns/follows_wan.tf` | tofu creates it. `wan-dns` keeps it on the active WAN |
| The reservation of `192.168.4.21` | `unifi_client.vaultwarden`, `tofu/unifi/clients.tf` | the controller first, then tofu |

## How traffic flows

1. A client connects to the home's line on 443 (or 80).
2. The gateway forwards it to the ingress VM, `192.168.4.16`.
3. HAProxy reads the name and sends the connection to `192.168.4.21` with a
   PROXY v2 header that holds the client's address. On 443 it does not open
   TLS.
4. nginx on this VM reads the PROXY header, ends TLS and sends the request to
   Vaultwarden on `127.0.0.1:8222`. The WebSocket notifications use the same
   port.

nginx trusts the PROXY header from `192.168.4.16` only, and the firewall
admits 80 and 443 from that address only. A connection without the header
fails, so a direct test from another host does not work. Test through the
ingress instead (below).

- **Port 80:** nginx answers ACME HTTP-01 challenges and sends every other
  request to `https://` with a 301.
- **Other names:** a name that this host does not serve gets a 421, and a
  TLS handshake for it is refused ([ingress.md, "A tenant's
  certificates"](ingress.md#a-tenants-certificates)).
- **The client's address:** nginx puts it in `X-Real-IP`, which Vaultwarden
  uses for its logs and its limits per address.

`www.bitwarden.penchev.dev` is not in DNS.

## The firewall

| Direction | What | From or to |
|---|---|---|
| In | TCP 80, 443 | `192.168.4.16`, the ingress VM, only |
| In | TCP 22 | The root plane (`192.168.5.15`), which deploys the VM, and the networks in `nixos/admin-sources.nix` |
| Out | Any public address | DNS to `1.1.1.1` and `1.0.0.1`, NTP to `*.nixos.pool.ntp.org`, Let's Encrypt, R2, `cache.nixos.org` |
| Out | Private, link-local and multicast addresses | Refused by `servacho.egress` |

Dmz → Gateway allows no NTP ([unifi-browser-changes.md](unifi-browser-changes.md)),
so the host uses NixOS's public NTP pool. Traffic inside VLAN 4 does not pass
the gateway. Thus the host's own rules are the only barrier between it and
its neighbours: ingress, os-tues and the intercom Mac mini.

To see refused connections:

```bash
journalctl -k -g servacho-ssh-refused
journalctl -k -g servacho-egress
nft list set inet servacho-egress refused4
```

## Secrets

The root OpenBao holds three values at `secret/vaultwarden`:

| Key | Use | On the VM |
|---|---|---|
| `r2_access_key_id` | The R2 API token's access key | `AWS_ACCESS_KEY_ID` in `/var/lib/secrets/vaultwarden/restic-env` |
| `r2_secret_access_key` | The R2 API token's secret | `AWS_SECRET_ACCESS_KEY` in the same file |
| `restic_password` | The restic repository's password | `/var/lib/secrets/vaultwarden/restic-password` |

`tofu/vaultwarden.tf` reads them and gives them to the `nixos-vm` module as
`extra_files`. nixos-anywhere writes the files into the new system during the
install, as root with mode 0600. They never go into the Nix store or this
repository. The plan reads them, so they are in the local state on the root
plane, as every other secret of this repository is.

**The install is the only time tofu writes these files.** A change in OpenBao
does not reach the installed VM and does not start a reinstall. Never
reinstall the VM to change a secret ([Replacing the VM](#replacing-the-vm)).

Vaultwarden itself uses no secret from outside. It has no `ADMIN_TOKEN`, so
its admin page is off, and it has no SMTP. Sign-ups are closed.

These settings come from Nix only. Values in `config.json`, which the admin
page writes, take priority over them. Thus:

- `vaultwarden.service` does not start while `/var/lib/vaultwarden/config.json`
  exists. Its log tells you to examine the file and delete it.
- nginx returns 404 for `/admin`, even if a `config.json` sets an admin
  token.

### Running restic on the root plane

A new VM gets its secrets from OpenBao, not from the old VM. Thus run restic
on the root plane with the values in OpenBao to make sure that they open the
repository. This is the same command that made the repository.

1. Connect to the root plane: `ssh servacho-managment-plane@192.168.5.15`,
   then `sudo -i`.
2. Sign in to OpenBao. It asks for the root token.

   ```bash
   export BAO_ADDR=http://127.0.0.1:8200 && bao login -no-print
   ```

3. Define `bao_restic`. It reads the three values from OpenBao each time it
   runs, and gives them to restic in its environment, not on its command
   line.

   ```bash
   bao_restic() {
     AWS_ACCESS_KEY_ID=$(bao kv get -mount=secret -field=r2_access_key_id vaultwarden) \
     AWS_SECRET_ACCESS_KEY=$(bao kv get -mount=secret -field=r2_secret_access_key vaultwarden) \
     RESTIC_PASSWORD=$(bao kv get -mount=secret -field=restic_password vaultwarden) \
     nix shell nixpkgs#restic --command restic -o s3.region=auto \
       -r s3:https://f31a5f45e3acc00ea97cbb7a2d52368a.eu.r2.cloudflarestorage.com/penchev-vaultwarden-backup "$@"
   }
   ```

4. When you are done, remove the OpenBao token: `rm ~/.vault-token`.

### Rotating a secret

Never put a secret value on a command line. It goes into the shell history
and the process list. Give it on stdin or from a file with mode 0600.

**An R2 key:** OpenBao gets the new key first, and the old token stays valid
until both copies of the new key work.

1. Make a new R2 API token with access to `penchev-vaultwarden-backup` only.
2. On the root plane, sign in to OpenBao and define `bao_restic`
   ([Running restic on the root plane](#running-restic-on-the-root-plane)).
3. Put the new access key in OpenBao. `read` waits for it, and shows nothing
   as you paste.

   ```bash
   read -rs R2_ID && printf %s "$R2_ID" | bao kv patch -mount=secret vaultwarden r2_access_key_id=-; unset R2_ID
   ```

4. Put the new secret in OpenBao the same way.

   ```bash
   read -rs R2_SECRET && printf %s "$R2_SECRET" | bao kv patch -mount=secret vaultwarden r2_secret_access_key=-; unset R2_SECRET
   ```

5. Run `bao_restic snapshots`. It must list the snapshots.
6. On the VM as root, edit `/var/lib/secrets/vaultwarden/restic-env` with an
   editor. Keep it as two `KEY=value` lines, with mode 0600.
7. Run `systemctl start restic-backups-vaultwarden.service`.
8. Make sure that the run succeeds:
   `journalctl -u restic-backups-vaultwarden -n 50`.
9. Delete the old token in Cloudflare.

**The restic password:** the old key stays in the repository until OpenBao
and the VM both hold the new password, and both open the repository with it.
At each step, a stored password opens the repository.

1. On the root plane, sign in to OpenBao and define `bao_restic`
   ([Running restic on the root plane](#running-restic-on-the-root-plane)).
2. Write a new password to a file with mode 0600:

   ```bash
   (umask 077 && head -c 32 /dev/urandom | base64 | tr -d '\n' > /root/restic-new)
   ```

3. Run `bao_restic key list`. Note the id of the current key, which has a
   `*`. This is the old key.
4. Add the new password as a second key:
   `bao_restic key add --new-password-file /root/restic-new`.
5. Put it in OpenBao:
   `bao kv patch -mount=secret vaultwarden restic_password=@/root/restic-new`.
6. Run `bao_restic key list`. It must open the repository, and the `*` must
   now be on the new key.
7. Show the new password one time, and copy it: `cat /root/restic-new; echo`.
8. On the VM as root, write it to the host's file. `read` waits for it, and
   shows nothing as you paste.

   ```bash
   read -rs PW && (umask 077 && printf %s "$PW" > /var/lib/secrets/vaultwarden/restic-password); unset PW
   ```

9. On the VM, run `systemctl start restic-backups-vaultwarden.service`. Then
   make sure that the run succeeds:
   `journalctl -u restic-backups-vaultwarden -n 50`.
10. On the root plane, remove the old key: `bao_restic key remove <old id>`.
11. Delete `/root/restic-new` and the OpenBao token:
    `rm /root/restic-new ~/.vault-token`.

## The certificate

nginx uses a Let's Encrypt certificate for `bitwarden.penchev.dev`. NixOS's
`security.acme` gets it with lego, through HTTP-01 on port 80, through the
ingress. The ACME account has no email address.

**While the name does not point at this VM, the order fails.** Let's
Encrypt cannot reach the VM. This is expected:

- NixOS puts a self-signed certificate in place first, so nginx starts.
- An order that fails while lego has no certificate to renew exits with code
  10. `acme-order-renew-bitwarden.penchev.dev.service` counts 10 as a success,
  so the failure does not fail a deploy. The certificate in use stays. A failed
  renewal exits with 11, and that fails the unit.
- lego registers the ACME account before it tries the challenge. So the
  account exists after the first boot, and the nightly backup holds it.
- `acme-renew-bitwarden.penchev.dev.timer` tries again each day.

[Check the certificates](../.github/workflows/certificates.yaml) looks at the
certificate from outside each day. It fails when less than 12 days are left.

To test the VM through the ingress without DNS, from outside the home:

```bash
curl -k --resolve bitwarden.penchev.dev:443:<the line address> https://bitwarden.penchev.dev/alive
```

**When the name points at this VM,** get the certificate at once instead
of waiting for the timer:

1. Run `systemctl start acme-order-renew-bitwarden.penchev.dev.service`.
2. Examine the certificate from outside. On a new VM it must have a new issue
   date. On the same VM, the old certificate stays if it is not due. The unit
   reports success with exit code 10 too, so its status proves nothing.
   `acme-success` proves nothing either, because it stays from an earlier order.

   ```bash
   openssl s_client -connect bitwarden.penchev.dev:443 -servername bitwarden.penchev.dev </dev/null | openssl x509 -noout -issuer -dates -text | grep -E 'issuer|not(Before|After)|Public-Key'
   ```

A CAA record pins the name to this ACME account:
`0 issue "letsencrypt.org; accounturi=https://acme-v02.api.letsencrypt.org/acme/acct/4079749961"`
(`bitwarden_caa` in `tofu/dns/penchev_dev.tf`). No other account and no other
certificate authority can get a certificate for the name. Thus a restore must
bring back the account ([Restoring](#restoring)). If the account is lost,
register a new one on the VM, then change the `accounturi` in a pull request
before the certificate expires.

To read the pin back: `dig +short CAA bitwarden.penchev.dev @tara.ns.cloudflare.com`.

## Backup

Two units make each backup:

1. `backup-vaultwarden.service`, from NixOS's Vaultwarden module, writes a
   copy to `/var/backup/vaultwarden`. It takes the database with sqlite's
   `.backup`, which is consistent while Vaultwarden runs. It copies every
   other file of the data directory: `rsa_key*`, `attachments/`, `sends/`,
   and `config.json` if there is one ([Secrets](#secrets)).
2. `restic-backups-vaultwarden.service` requires the first unit and runs
   after it. It backs up `/var/backup/vaultwarden` and the ACME account
   (`/var/lib/acme/.lego/accounts`) to R2. Then it prunes old snapshots and
   reads 10% of the repository's data to make sure that it is intact.

restic never reads the live `db.sqlite3` or its WAL. If the copy of the database
fails or is damaged, the first unit fails and restic does not run.

| What | When |
|---|---|
| `restic-backups-vaultwarden.timer` | 20:00 UTC, plus up to 30 minutes. A run that the VM missed while off starts at boot |
| `backup-vaultwarden.timer` (the module's own, local copy only) | 23:00 UTC, and at each boot before Vaultwarden starts |
| Snapshots kept | Every snapshot of the last 90 days, then the newest of each month for 24 months |

The 90 days are there for a reinstall that nobody sees. The new VM backs up
an empty vault each night, and those snapshots are the newest of their week
and month. Prune keeps the last good snapshots for 90 days after the newest
snapshot.

Left out: `icon_cache/`, which Vaultwarden fetches again, and `tmp/`. The copy
never deletes, so an attachment or a send deleted in Vaultwarden stays in
`/var/backup/vaultwarden` and in later snapshots. After a restore such files
are unused.

`restic-vaultwarden` on the VM runs restic, as root, with the repository,
the password and the R2 keys of the backup:

```bash
restic-vaultwarden snapshots
restic-vaultwarden ls latest
journalctl -u restic-backups-vaultwarden -n 50
systemctl list-timers 'restic-*' 'backup-*'
```

### Making a fresh snapshot

```bash
systemctl start restic-backups-vaultwarden.service
restic-vaultwarden snapshots --latest 1
```

The start waits until the run ends. The snapshot's time must be after the
start.

### Checking a restore

Do this check on the root plane. It uses the values in OpenBao, which a new
VM gets at install. Thus it proves that a new VM can open the repository and
restore the vault. It changes nothing on the VM.

1. Sign in to OpenBao and define `bao_restic`
   ([Running restic on the root plane](#running-restic-on-the-root-plane)).
2. Run `bao_restic snapshots`. Note the id of the newest snapshot and make
   sure that its time is the one you expect.
3. Restore it into a new directory:
   `dir=$(mktemp -d) && bao_restic restore <id> --target "$dir"`.
4. Run
   `nix shell nixpkgs#sqlite --command sqlite3 "$dir/var/backup/vaultwarden/db.sqlite3" 'PRAGMA integrity_check'`.
   It must print `ok`.
5. Run
   `nix shell nixpkgs#sqlite --command sqlite3 "$dir/var/backup/vaultwarden/db.sqlite3" 'SELECT count(*) FROM users; SELECT count(*) FROM ciphers;'`.
   The counts must match the vault.
6. Make sure that `rsa_key.pem` is in `$dir/var/backup/vaultwarden/`.
7. Make sure that `$dir/var/lib/acme/.lego/accounts/` holds an
   `account.json` and a key. `account.json` must name the account of the CAA
   record ([The certificate](#the-certificate)).
8. Delete the copy and the OpenBao token: `rm -rf "$dir" ~/.vault-token`.

On the VM, `restic-vaultwarden` runs the same commands with the VM's own
files. That proves only that the VM's files are correct.

## Restoring

Use this on the same VM, or on a new VM after a reinstall. Do the steps as
root on the VM. A new VM needs the secrets of its install: tofu writes them
from OpenBao, so OpenBao must hold the current values. [Checking a
restore](#checking-a-restore) proves that it does.

1. Stop Vaultwarden and the backups, so that no backup holds a half-restored
   vault:
   `systemctl stop vaultwarden.service backup-vaultwarden.timer restic-backups-vaultwarden.timer acme-renew-bitwarden.penchev.dev.timer`.
2. Find the snapshot: `restic-vaultwarden snapshots`.
3. Run `restic-vaultwarden restore <id> --target /root/restore`.
4. Run
   `sqlite3 /root/restore/var/backup/vaultwarden/db.sqlite3 'PRAGMA integrity_check'`.
   If it does not print `ok`, stop and try an older snapshot. An empty database
   is `ok` too, so also make sure that `SELECT count(*) FROM ciphers` gives the
   right number.
5. Move the current data out of the way:
   `mv /var/lib/vaultwarden /root/vaultwarden-before-restore`.
6. Forget the last version, so that the next start keeps a copy of the restored
   database: `rm -f /var/lib/vaultwarden-copies/last`. Then copy the restored
   data in:
   `cp -a /root/restore/var/backup/vaultwarden /var/lib/vaultwarden`.
7. Give it to Vaultwarden. The user's uid is not fixed, so a new VM can have
   another one:
   `chown -R vaultwarden:vaultwarden /var/lib/vaultwarden && chmod 0700 /var/lib/vaultwarden`.
8. If `/var/lib/vaultwarden/config.json` exists, examine it, then delete it.
   Vaultwarden does not start while it exists ([Secrets](#secrets)). A
   `config.json` from the droplet can turn sign-ups or the admin page on.
   Put a setting that you need in `configuration.nix` instead.
9. Replace the ACME account. A new VM has registered another one, which the
   CAA record refuses:

   ```bash
   rm -r /var/lib/acme/.lego/accounts
   cp -a /root/restore/var/lib/acme/.lego/accounts /var/lib/acme/.lego/accounts
   ```

10. Set the account's owner again: `systemctl restart acme-setup.service`.
    Step 12 changes an account from an older lego to the new layout.
11. Start Vaultwarden and the backups:
    `systemctl start vaultwarden.service backup-vaultwarden.timer restic-backups-vaultwarden.timer acme-renew-bitwarden.penchev.dev.timer`.
12. If the name points at this VM, get a certificate with the restored
    account: `systemctl start acme-order-renew-bitwarden.penchev.dev.service`.
    Then examine it from outside ([The certificate](#the-certificate)).
13. Sign in with a Bitwarden client and make sure that the vault is there.
14. Make a fresh snapshot ([Making a fresh snapshot](#making-a-fresh-snapshot)).
15. Delete `/root/restore` and `/root/vaultwarden-before-restore`.

The restored `rsa_key.pem` signs the clients' tokens, so the clients stay
signed in. Without it, every client must sign in again.

## Replacing the VM

The VM holds the only live copy of the vault. A reinstall partitions the disk
again, so the vault on it is gone. The new VM starts with an empty database
and a new RSA key, and its first nightly backup holds that empty vault.

**Rule: do not merge or apply a plan that replaces or destroys the VM until a
fresh restic snapshot exists and a restore from it is checked from the root
plane.**

`terraform_data.vaultwarden_reinstall_guard` in `tofu/vaultwarden.tf` makes
such a plan fail. It changes with the module's `installation_id`, which
changes exactly when the VM is created, replaced or installed again. Thus a
plan that replaces either of these also replaces the guard, and its
`prevent_destroy` stops the plan:

- `module.vaultwarden.proxmox_virtual_environment_vm.this`
- `module.vaultwarden.terraform_data.installation`, which starts a new
  install

To replace the VM on purpose:

1. Stop Vaultwarden, so that the snapshot holds the last change:
   `systemctl stop vaultwarden.service`.
2. Make a fresh snapshot ([Making a fresh snapshot](#making-a-fresh-snapshot)).
3. Check a restore from it on the root plane
   ([Checking a restore](#checking-a-restore)).
4. Note the snapshot's id.
5. In the pull request that replaces the VM, remove `prevent_destroy` from
   the guard. Give the snapshot's id in the pull request.
6. Apply. Then restore that snapshot on the new VM ([Restoring](#restoring)).
7. Put `prevent_destroy` back in the next pull request. Also replace the VM's
   SSH key in `scripts/nixos-update/known_hosts`.

Never reinstall to rotate a secret ([Rotating a secret](#rotating-a-secret)).

## Updates

The host gets its updates at night, without a person
([nixos-updates.md](nixos-updates.md)). A new version can change the database at
its first start. An older version then still starts, but the clients cannot
synchronise.

[database.sh](../nixos/hosts/vaultwarden/database.sh) runs before each start of
Vaultwarden:

- **Before the first start of another version**, it copies the database to
  `/var/lib/vaultwarden-copies`. The name has the time and the version that used
  the database until then. The copies stay for 30 days. The off-site backup does
  not hold them.
- **If a newer version changed the database**, it refuses the start of the older
  one. Nothing changes the database then, so no saved password is lost.
- **If the database is gone or damaged**, it refuses the start too. Without this,
  Vaultwarden makes an empty vault.

NixOS 26.05 does not have this script.

`journalctl -u vaultwarden` gives the reason of a refusal. The clients can still
read their copy of the vault.

**"A newer version changed ..."** Choose one:

1. **Go forward again.** This loses nothing. Start the newer system in the GRUB
   menu and keep it ([nixos-updates.md, "When an update
   fails"](nixos-updates.md#when-an-update-fails), step 2), or deploy it again.
2. **Use the copy from before the update.** This loses each change after it.
   `ls -l /var/lib/vaultwarden-copies` gives the names.

   ```bash
   systemctl stop vaultwarden.service &&
     newer=$(mktemp -d /root/newer-database.XXXXXX) &&
     find /var/lib/vaultwarden -maxdepth 1 -name 'db.sqlite3*' -exec mv -t "$newer" {} + &&
     rm -f /var/lib/vaultwarden-copies/last &&
     install -o vaultwarden -g vaultwarden -m 0600 /var/lib/vaultwarden-copies/<copy>.sqlite3 /var/lib/vaultwarden/db.sqlite3 &&
     systemctl start vaultwarden.service
   ```

   Keep the `newer-database` directory. It is the only place with the changes
   after the update.

**"... is gone", "... is damaged", "... cannot be read", "... is not a
Vaultwarden database" or "The copy of ... is not good"**:

1. Stop the backups: `systemctl stop backup-vaultwarden.timer restic-backups-vaultwarden.timer`.
2. Look at the last local copy:
   `sqlite3 /var/backup/vaultwarden/db.sqlite3 'PRAGMA integrity_check; SELECT count(*) FROM ciphers'`.
   If there is a `db.sqlite3.old`, a backup stopped in the middle, so look at that
   file instead. If the result is `ok` and the right number of items, run the
   commands above with this file in place of the copy. Then start the timers
   again.
3. If not, restore the newest snapshot that has the right number
   ([Restoring](#restoring)).

lego can also move the ACME account to a new layout. lego 4 (NixOS 26.05) cannot
use an account from lego 5: each renewal fails, and the certificate ends. After a
return to lego 4, restore `/var/lib/acme/.lego/accounts` from a restic snapshot
from before the update ([Restoring](#restoring), steps 2, 3, 9, 10 and 12).

## Known gaps

- **One VM on one host.** It fails with the host. The backup is off-site, so
  the vault survives a lost host, but a restore needs a new VM.
- **The PROXY header is trusted by address.** With the Proxmox firewall off,
  root on another VM on VLAN 4 (os-tues has student shells) can take
  `192.168.4.16` by ARP spoofing. It can then forge clients' addresses,
  which affects Vaultwarden's logs and its limits per address. TLS still
  ends on this VM, so it cannot read the traffic of real clients.
- **HAProxy's health checks** open a connection to 80 and 443 every 5 s and
  send no request.
- **The secrets reach the VM only at install** ([Secrets](#secrets)).
- **The guard sees only OpenTofu plans** ([Replacing the VM](#replacing-the-vm)).
  It does not stop a VM deleted in Proxmox or a reinstall by hand.
- **The backup check reads 10% of the data each night.** A damaged pack
  stays unnoticed until a check or a restore reads it.
