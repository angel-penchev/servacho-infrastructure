# servacho-infrastructure
Infrastructure-as-code for my home server.

This repository owns what every organisation on the server shares: the Proxmox
host, UniFi and the VLANs, each organisation's pool, Proxmox user and token,
the root management plane, every organisation's management plane, the
ingress VM that routes the internet's 80 and 443 to each tenant by name
([docs/ingress.md](docs/ingress.md)), and the owner's own VMs, such as the
password vault ([docs/vaultwarden.md](docs/vaultwarden.md)) and the Minecraft
server ([docs/minecraft.md](docs/minecraft.md)). It is applied from the root
plane.

| Repository | Owns | Applied from |
|---|---|---|
| this one | The shared layer above | The root plane |
| [qoax-community/qoax-infrastructure](https://github.com/qoax-community/qoax-infrastructure) | Everything in Qoax's pool | Qoax's plane |
| [SUGAMING-club/sugaming-infrastructure](https://github.com/SUGAMING-club/sugaming-infrastructure) | Everything in SUGAMING's pool | SUGAMING's plane |
| [infrastructure-reusables](https://github.com/angel-penchev/infrastructure-reusables) | The NixOS and OpenTofu modules all of the above share | — |

- `tofu/`: the OpenTofu the root plane applies; see [tofu/README.md](tofu/README.md).
- `nixos/`: the root plane's and the organisations' planes' NixOS hosts; see [nixos/README.md](nixos/README.md).
- `docs/`: runbooks, among them [tenant-management-planes.md](docs/tenant-management-planes.md)
  and [nixos-updates.md](docs/nixos-updates.md), the automatic security updates of the hosts.
