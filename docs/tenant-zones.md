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
| `Allow Qoax plane to Proxmox`, `Allow SUGAMING plane to Proxmox` | The tenant's plane, `.15` | Internal, Proxmox `192.168.5.10` | 8006 | The plane's OpenTofu manages its pool through the Proxmox API. The provider has no `ssh` block, so the node's 22 stays closed. SUGAMING has no pipeline yet, but its plane holds its token. |
| `Allow Qoax plane to Qoax Public Servers` | Qoax, `192.168.10.15` | Dmz, the whole Qoax Public Servers network | 22 | Qoax's plane deploys `qoax-broadcast-srt` (`192.168.12.23`) and installs new VLAN 12 hosts at their DHCP addresses. |
| `Allow ingress to <tenant>` (`tofu/unifi/ingress.tf`) | Dmz, the ingress VM `192.168.4.16` | The tenant's servers in `nixos/hosts/ingress/tenants.json` | Their ports, 80 and 443 | Public HTTP and HTTPS through the ingress, and HAProxy's health checks ([ingress.md](ingress.md)). Today only `qoax-broadcast` at `192.168.10.24`. |
| `Allow Main SSH to Qoax`, `… to SUGAMING` | Internal, the Main network | The whole tenant zone | 22 | Admin SSH. The SSH keys on each host decide who gets in. Some hosts also limit the sources to `admin-sources.nix`. Others accept any source, the planes and the k3s nodes among them, so for those the gateway is the only source filter. |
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

## Verification after an apply that changes the zones

1. Run a plan on `main`, or read the next pull request's plan. It must show
   no changes in `module.unifi`. A policy the controller paused shows as
   `enabled = false -> true`.
2. Run the `Unseal the management planes` workflow by hand. The step in the
   apply runs before the apply, so it does not test the new policies. Both
   lines must say `unsealed`.
3. Run a plan in qoax-community/qoax-infrastructure. It must refresh its VMs
   through `192.168.5.10:8006`.
4. From Main or a VPN, read the ingress VM's exporter:
   `curl -s http://192.168.4.16:8405/metrics | grep haproxy_server_status`.
   Every server must have `state="UP"` at `1`. Then open
   `https://ontime.qo.ax`.
5. From Main and from a VPN, open SSH to `192.168.10.15` and
   `192.168.13.15`.
6. From Main, run `nc -vz -w 3 192.168.10.24 4001`. It must fail: no policy
   opens 4001, and Companion uses its secret address on `ontime.qo.ax`.
7. In the UniFi UI, open Settings → Policy Engine → Zones. Qoax VPS and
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
  2. Edit the `Qoax` zone, and move Qoax VPS back to Internal. Do the same
     for `SUGAMING` and SUGAMING VPS.
  3. Edit `Allow ingress to qoax-broadcast`, and set its destination zone
     back to Internal.
  4. Revert the pull request that made the zones, and merge the revert. Its
     plan must delete the two zones and their policies. It shows no change
     to the ingress policy, because step 3 set its zone already. Steps 2
     and 3 come first because the controller's behaviour is not known when
     it deletes a zone that still holds a network.
  5. Run the verification above.
