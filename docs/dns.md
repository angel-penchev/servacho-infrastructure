# DNS: penchev.dev

`penchev.dev` is a zone on Cloudflare, in "Angel.penchev.tsb@gmail.com's
Account". Every record in it is managed here, in one module: `tofu/dns/`,
called from `tofu/dns_module.tf`. It passes the records to
infrastructure-reusables' `tofu/modules/cloudflare-dns`, which makes them. Change records in its files, not in the
dashboard. The next apply puts a changed record back, and a record added only
in the dashboard stays unmanaged.

The organisation's zones (`qo.ax` and the others) are in the Quackstack
account and in qoax-infrastructure, its `docs/dns.md`. They use the same
reusable module.

| What | Where |
|---|---|
| Registrar | Squarespace. Nameservers `plato.ns.cloudflare.com` and `tara.ns.cloudflare.com`. No DS records: DNSSEC is off |
| Zone ID and the module call | `tofu/dns/zones.tf`. The records are `module.dns.module.records.cloudflare_dns_record.this`, keyed `<zone>/<record>` (`penchev.dev/www_a`) |
| The records | `tofu/dns/penchev_dev.tf` |
| Records that point at the home | `tofu/dns/follows_wan.tf` (below) |

Names are written in full (`penchev.dev`, not `@`), and TXT contents without
quotes, as the API returns them for this zone. Otherwise every plan shows
changes. Every record has a comment that says what it is for. Cloudflare's
free plan allows 100 characters in a comment.

## Records

| Records | What they are |
|---|---|
| `penchev.dev`, `www`, `eleggo` A, proxied | Redirected by Cloudflare (`tofu/dns/redirects.tf`): `penchev.dev` and `www` to `https://github.com/angel-penchev`, `eleggo` to `https://github.com/braind3d/eleggo`. Every path goes to the same page. The address, `192.0.2.1`, is a documentation address that Cloudflare never connects to. There is no `www.eleggo`: Universal SSL does not cover a name two levels below the zone |
| `os-homework-ollama` A | servacho's WAN1. The gateway forwards no port for it |
| `penchev.dev` MX, SPF, Google site verification, `google._domainkey`, `_dmarc` | Mail in qo.ax's Google Workspace. `_dmarc` is `p=none` |
| `vpn` A, DNS only, TTL 60 | The StKr WireGuard Server on the gateway, UDP 51820 (`tofu/unifi/vpn.tf`). It follows the WAN (below) |
| `bitwarden` CAA | `issue` for Let's Encrypt, pinned to the vaultwarden VM's ACME account ([vaultwarden.md](vaultwarden.md#the-certificate)) |
| `bitwarden` A, DNS only, TTL 60 | Vaultwarden on the `vaultwarden` VM, through the ingress VM ([vaultwarden.md](vaultwarden.md)). It follows the WAN (below). It has no AAAA record and no `www.` name |
| `mc` A, DNS only, TTL 60 | The Minecraft server on the `minecraft` VM, TCP 25565 ([minecraft.md](minecraft.md)). It follows the WAN (below). It has no AAAA record, because a port forward is IPv4 only |

## Records that follow the WAN

A record in `tofu/dns/follows_wan.tf` gets `[follows-wan]` at the end of its
comment from the module. OpenTofu creates it on WAN1 and then ignores its address
(`ignore_changes = [content]`). `wan-dns` on the root plane moves the address
to the active WAN ([wan-dns.md](wan-dns.md)). It reads the zones from the root
OpenBao at `secret/cloudflare-zones` and the token at `secret/cloudflare`. The
module writes the zones and the `wan-dns` policy.

The WireGuard server listens on WAN1 only. While WAN2 is active, `vpn` points
at an address with no WireGuard server.

## The token

The provider and `wan-dns` read a Cloudflare API token from the root OpenBao at
`secret/cloudflare` (`api_token`). Make it in the Cloudflare dashboard, under
My Profile -> API Tokens -> Create Token -> Custom token:

- **Permissions:** Zone -> DNS -> Edit, and Zone -> Single Redirect -> Edit
  for the redirects.
- **Zone Resources:** Include -> Specific zone -> `penchev.dev`.
- **Client IP Address Filtering** (optional): `46.10.181.183` and
  `87.126.144.74`, servacho's two WANs.

A new zone in the account needs to be added to the token.

Store it on the root plane: `ssh servacho-managment-plane@192.168.5.15`,
then `sudo -i`. Log in to its OpenBao with the root token. Run each command
on its own: `bao login` and `read` each wait for input.

1. Sign in to OpenBao. It asks for the root token.

   ```bash
   export BAO_ADDR=http://127.0.0.1:8200 && bao login -no-print
   ```

2. Store the token. `read` waits for it, and shows nothing as you paste.

   ```bash
   read -rs CF_TOKEN && printf %s "$CF_TOKEN" | bao kv put -mount=secret cloudflare api_token=-; unset CF_TOKEN
   ```

3. Remove the OpenBao token.

   ```bash
   rm ~/.vault-token
   ```

Without the token, every plan fails when it reads the secret.

## Log

- **2026-12-01:** the zone moved from DigitalOcean DNS to Cloudflare. The 33
  records were copied from DigitalOcean's API into a new zone with no record
  scan. Both of Cloudflare's nameservers then answered the same as
  `ns1.digitalocean.com` for every name and type. Then the nameservers were
  changed at Squarespace. After that, `vpn` moved from the droplet to the home
  WAN, and its AAAA record was deleted. The API made the 32 records outside
  the state. A one-time file of import blocks, `tofu/imports_dns.tf`, adopted
  them in the apply of #122. A later change deleted that file.
