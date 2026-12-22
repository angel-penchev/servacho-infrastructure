# Tenant zones

Each organisation's VLAN is in a UniFi firewall zone of its own. The gateway
blocks a custom zone to and from every other zone, except to External and
Gateway, and from Gateway. So a tenant VM cannot open a connection to Proxmox, the root plane,
the JetKVMs, Main, the other tenant or the switches and access points on
VLAN 99. The gateway itself stays open to it
([What stays blocked](#what-stays-blocked)). The policies below open only the flows the tenants need, each
limited by source, destination and port (#104).

| Zone | Network | Code |
|---|---|---|
| `Qoax` | Qoax VPS, VLAN 10, `192.168.10.0/23` | `unifi_firewall_zone.qoax`, `tofu/unifi/tenants.tf` |
| `SUGAMING` | SUGAMING VPS, VLAN 13, `192.168.13.0/24` | `unifi_firewall_zone.sugaming`, `tofu/unifi/tenants.tf` |

Traffic inside one VLAN does not go through the gateway, so no policy
applies to it: a plane and the VMs on its VLAN, and the nodes of a k3s
cluster. Layer-2 attacks inside one VLAN, such as ARP spoofing of a plane's
address, are outside what a zone can stop.

## The flows the policies open

Each policy is an ALLOW for TCP over IPv4, with return traffic allowed
(`create_allow_respond`).

| Policy | Source | Destination | Port | Why |
|---|---|---|---|---|
| `Allow root plane to Qoax`, `… to SUGAMING` | Internal, the root plane `192.168.5.15` | The whole tenant network | 22 | The root plane deploys each tenant plane, bootstraps its OpenBao and unseals it over SSH (`scripts/lib/tenant-plane.sh`), on every apply and every 30 minutes. A new or replaced plane VM is installed at the address its installer gets from DHCP, so `.15` alone is not enough. |
| `Allow Qoax plane to Proxmox`, `Allow SUGAMING plane to Proxmox` | The tenant's plane, `.15` | Internal, Proxmox `192.168.5.10` | 8006 | The plane's OpenTofu manages its pool through the Proxmox API. The provider has no `ssh` block, so the node's 22 stays closed. SUGAMING's pipeline is SUGAMING-club/sugaming-infrastructure. |
| `Allow Qoax plane to Qoax Public Servers` | Qoax, `192.168.10.15` | Dmz, the whole Qoax Public Servers network | 22 | Qoax's plane deploys `qoax-broadcast-srt` (`192.168.12.23`) and the WireGuard VM `qoax-member-vpn` (`192.168.12.17`), and installs new VLAN 12 hosts at their DHCP addresses. |
| `Allow ingress to <tenant>` (`tofu/unifi/ingress.tf`) | Dmz, the ingress VM `192.168.4.16` | The tenant's servers in `nixos/hosts/ingress/tenants.json` | Their ports, 80 and 443 | Public HTTP and HTTPS through the ingress, and HAProxy's health checks ([ingress.md](ingress.md)). Today `qoax-broadcast` at `192.168.10.24`, and `qoax-internal-tools` at `192.168.10.21` and `.22`, both in one policy. |
| `Allow Main SSH to Qoax`, `… to SUGAMING` | Internal, the Main network | The whole tenant zone | 22 | Admin SSH. The SSH keys on each host decide who gets in. Some hosts also limit the sources to `admin-sources.nix`. Others accept any source, the planes and the qoaxhack k3s nodes among them, so for those the gateway is the only source filter. |
| `Allow Vpn SSH to Qoax`, `… to SUGAMING` | The whole Vpn zone: Teleport, OpenVPN and WireGuard | The whole tenant zone | 22 | The same admins, remote. |

The admins' sources are those of `nixos/admin-sources.nix`: Main and the three
VPN subnets.

Teleport (`192.168.7.0/24`) is not a network object, so Settings → Policy
Engine → Zones lists only the OpenVPN and WireGuard servers in `Vpn`. The
gateway still applies the `Vpn` zone's policies to Teleport clients. In the
flow log, a flow from a Teleport client matches the same Vpn → Internal and
Vpn → Dmz policies as a flow from WireGuard. So the `Vpn` policies above
cover Teleport, and no policy names its subnet.

## The flows that need no policy

| Flow | Why |
|---|---|
| Tenant hosts to the internet: DNS (`1.1.1.1`, Quad9), NTP (the public pool), GitHub, the Nix caches, Cloudflare, container registries | A custom zone may reach External. |
| An installer on a new VM to the gateway: DHCP, and the DNS server that DHCP gives | A custom zone may reach Gateway. |
| Plane to the hosts on its VLAN (SSH, the k3s API) | Same VLAN. |
| Main and Vpn to Qoax Public Servers | Internal and Vpn may reach Dmz. |
| Operators and Companion to Ontime on `qoax-broadcast` | They use `https://ontime.qo.ax`, through Cloudflare and the ingress, as any outside caller does. Only the ingress policy above applies. Companion uses its secret address there (qoax-infrastructure `docs/qoax-broadcast.md`). No policy opens Ontime's own port, 4001. |
| The internet to the WireGuard VM `qoax-member-vpn`, UDP 443 | The forward `qoax-member-vpn WireGuard` makes its own policy: External → Dmz, UDP 443, to `192.168.12.17` only. |
| Qoax members, through the WireGuard VM, to Qoax Public Servers | Same VLAN. The VM masquerades its peers, and its own filter passes VLAN 12 only (qoax-infrastructure `docs/qoax-member-vpn.md`). |
| The internet to a tenant | No port forward points into VLAN 10 or 13. A port forward makes its own policy. |

## What stays blocked

- Tenant to Internal, except the two flows above to Proxmox `8006`. This
  closes Proxmox's SSH, the root plane's SSH, the JetKVMs, Main and the
  UniFi devices on VLAN 99.
- Qoax to SUGAMING, and SUGAMING to Qoax.
- Tenant to Dmz, except Qoax's plane to Qoax Public Servers on 22.
- Tenant to IoT, Hotspot and Vpn.
- Main and Vpn to any tenant port other than 22, Ontime's 4001 on
  `qoax-broadcast` included. The k3s nodes admit the API (6443) only from
  their plane and their own cluster, so no policy opens it.
- Ping (ICMP) from Main, the VPNs and Proxmox to the tenants. To make sure
  that a VPN works, ping the gateway (`192.168.1.1`) or Proxmox
  (`192.168.5.10`). To make sure that you can reach a tenant host, test its
  SSH port, for example `nc -vz -w 3 192.168.10.15 22`.
- The WireGuard VM `192.168.12.17`, and so the Qoax members behind it, to
  every zone but External, to the other Dmz networks, and to the gateway
  except DNS, DHCP and ICMP. Dmz's predefined policies on the gateway block
  these. This includes the whole `Qoax` zone: the only Dmz → Qoax policy is
  the ingress policy, from `192.168.4.16`. The gateway does not stop Dmz →
  External. The VM's own filter stops its peers from reaching the internet
  through the VM. It also drops their traffic to the gateway addresses
  `192.168.10.1` and `192.168.12.1`.
- A tenant host to a port forward through the home's public address, for
  example `srt.qo.ax` to `qoax-broadcast-srt`. After the forward changes the
  destination, the gateway applies the rules from the tenant zone to Dmz. No
  host on VLAN 10 or 13 uses such an address.

The gateway itself stays open to the tenant zones: a custom zone may reach
Gateway on every port, the UniFi console's 443 included.

## Adding a flow

1. Find the source, the destination and the port. A flow inside one VLAN
   needs no policy.
2. Add a policy to `tofu/unifi/tenants.tf`. Give it a source zone, a
   destination zone, the narrowest addresses that work, one protocol and the
   ports. Declare `enabled = true` and `create_allow_respond = true`.
3. Add a row to the table above.
4. Open a pull request. Its plan must add only the new policy.

A tenant server behind the ingress needs no change here: its entry in
`tenants.json` makes its policy ([ingress.md](ingress.md)).

## Applying a change to the zones

- Apply outside a Qoax event. Make sure that no Qoax pipeline and no unseal
  run is in progress.
- From a zone's create until its policies exist, the gateway blocks the
  zone's flows. This takes some seconds. `ontime.qo.ax` is down until the
  ingress policy's update. HAProxy marks the server down after 10 s, and up
  again 10 s after the server answers.
- If the apply stops partway, run the `OpenTofu Apply` workflow on `main`
  again. The root plane is in no tenant zone, so the apply still works. If
  the second run fails too, follow [Rollback](#rollback).

## Verification after an apply that changes the zones

Do all steps but 6 directly after the apply. Step 6 waits for the next pull
request. Steps 1 to 6 also check a rollback. Steps 7 to 9 apply only while
the tenant zones exist.

1. Run the `Unseal the management planes` workflow by hand. The step in the
   apply runs before the apply, so it does not test the new policies. Both
   lines must say `unsealed`.
2. From the Qoax plane (`192.168.10.15`) and from the SUGAMING plane
   (`192.168.13.15`), run
   `curl -sk -o /dev/null -w '%{http_code}\n' https://192.168.5.10:8006/`.
   Each must print `200`.
3. From the Qoax plane, run `nc -vz -w 3 192.168.12.23 22`
   (`qoax-broadcast-srt`). It must succeed.
4. From Main or a VPN, read the ingress VM's exporter:
   `curl -s http://192.168.4.16:8405/metrics | grep haproxy_server_status`.
   Every server must have `state="UP"` at `1`. Then open
   `https://ontime.qo.ax`.
5. From Main and from a VPN, open SSH to `192.168.10.15` and
   `192.168.13.15`.
6. Read the plan of the next pull request in this repository. The plan
   workflow runs only on a pull request. The plan must show no changes in
   `module.unifi` other than the pull request's own. A policy the controller
   paused shows as `enabled = false -> true`. The next plan in
   qoax-community/qoax-infrastructure must refresh its VMs.
7. From the Qoax plane, run `nc -vz -w 3 192.168.5.10 22` and
   `nc -vz -w 3 192.168.5.15 22`. Both must fail: the gateway blocks a
   tenant from the SSH of Proxmox and of the root plane.
8. From Main, run `nc -vz -w 3 192.168.10.24 4001`. It must fail: no policy
   opens 4001, and Companion uses its secret address on `ontime.qo.ax`.
9. In the UniFi UI, open Settings → Policy Engine → Zones. Qoax VPS and
   SUGAMING VPS must be out of Internal, and every policy above must be
   enabled.

## Rollback

The root plane reaches the gateway (`192.168.1.1`, Internal to Gateway) and
Proxmox (Internal to Internal) through no tenant zone. So an apply from it
works whatever the tenant policies do.

- **One flow is missing.** Add its policy in a pull request (see
  [Adding a flow](#adding-a-flow)) and merge it.
- **Everything must go back at once.**
  1. In the UniFi UI, from Main, open Settings → Policy Engine → Zones.
  2. Edit each tenant zone that exists (`Qoax`, `SUGAMING`), and move its
     network (Qoax VPS, SUGAMING VPS) back to Internal. After an apply that
     stopped partway, only one zone can exist.
  3. Edit each `Allow ingress to <tenant>` policy for a server on VLAN 10 or
     13. If its destination zone is not Internal, set it back to Internal.
     Make sure that the policy is enabled, also when its zone is already
     Internal: the controller can pause a policy when a network changes
     zone. The revert removes its `enabled = true`, so the revert's plan
     does not show a paused policy.
  4. Revert the pull request that made the zones, and merge the revert. Its
     plan must delete the zones and the policies that the apply made. It
     shows no change to the ingress policies, because step 3 set their
     zones already. Steps 2 and 3 come first because the controller's
     behaviour is not known when it deletes a zone that still holds a
     network. Later changes also changed `docs/tenant-zones.md`, so the
     revert stops on a conflict in it. Delete the file to resolve the
     conflict. Keep the WireGuard VM's forward and reservation: they do
     not need the zones.
  5. Directly after the revert's apply, run steps 1 to 5 of
     [Verification after an apply that changes the zones][zone-checks].
     In the UniFi UI, make sure at the same time that Qoax VPS and SUGAMING
     VPS are in Internal, that the `Qoax` and `SUGAMING` zones are gone, and
     that each ingress policy from step 3 is enabled with its earlier
     source, destinations and ports. Do step 6 of that verification when
     the next pull request comes.
  6. Port 4001 on `qoax-broadcast` is open again to Main and the VPNs, until
     qoax-infrastructure removes its host rule
     (`nixos/hosts/qoax-broadcast/ontime.nix`).

[zone-checks]: #verification-after-an-apply-that-changes-the-zones

## Verification of the member VPN

Do these checks after the apply that imports the WireGuard VM's forward and
reservation, and after each change to them. The import changes nothing on
the controller, so the checks also test the forward from the controller
session ([unifi-browser-changes.md](unifi-browser-changes.md)). Dmz's
predefined policies block Dmz → Internal, so the checks also apply after a
rollback of the zones. A rollback deletes this file. Then read this
section from the commit before the revert, with
`git show <revert commit>^:docs/tenant-zones.md`.

Use two test peers from qoax-infrastructure `docs/qoax-member-vpn.md`: a
member's split-tunnel peer, and a peer that sends everything into the tunnel
(`AllowedIPs = 0.0.0.0/0`). Connect each from outside the home, for example
from a phone or a laptop on mobile data. Do not use a network whose own
subnets overlap the addresses below: its routes come before the tunnel, and
a timeout then proves nothing.

A blocked check must time out. A refusal means that the packet arrived.

1. In the UniFi UI, open Settings → Policy Engine → Policy Table.
   "Allow Port Forward qoax-member-vpn WireGuard" must show External → Dmz,
   UDP 443, to `192.168.12.17`. No user ALLOW policy may name
   `192.168.12.17`.
2. Connect each peer. On the VM, `wg show` must give a recent handshake for
   it. On each peer, make sure that the addresses of its steps go into the
   tunnel: steps 3 to 5 for the split-tunnel peer, step 6 for the
   full-tunnel peer. For example, run `ip route get 192.168.10.15` on Linux
   or `route get 192.168.10.15` on macOS on the split-tunnel peer, and the
   same for `192.168.5.10` on the full-tunnel peer.
3. From the split-tunnel peer, open a service on Qoax Public Servers, for
   example the SRT relay on UDP 8890 at `192.168.12.23` with an SRT client.
   It must answer. Then run `nc -vz -w 3 192.168.12.23 22`. It must time
   out, because the relay's source filter has no member list and drops the
   packet.
4. From the split-tunnel peer, run `nc -vz -w 3 192.168.10.15 22` and
   `nc -vz -w 3 192.168.10.24 22`. Both must time out.
5. From the same peer, each of these must time out:
   `nc -vz -w 3 192.168.10.24 4001` (Ontime),
   `nc -vz -w 3 192.168.10.31 6443` (the k3s API),
   `nc -vz -w 3 192.168.10.31 443` (a qoaxhack node) and
   `nc -vz -w 3 192.168.12.1 443` (the UniFi console on VLAN 12's gateway
   address).
6. From the full-tunnel peer, each of these must time out:
   `nc -vz -w 3 192.168.5.10 8006`, `nc -vz -w 3 192.168.5.10 22`,
   `nc -vz -w 3 192.168.5.15 22`, `nc -vz -w 3 192.168.1.1 443`,
   `nc -vz -w 3 192.168.13.15 22`, `nc -vz -w 3 192.168.4.16 443`,
   `nc -vz -w 3 192.168.4.16 8405` and `curl -m 5 -sS https://1.1.1.1`.
7. At the next WAN failover test, `vpn.qo.ax` must move to WAN2 within about
   three minutes ([wan-dns.md](wan-dns.md)), and a peer must connect again.
