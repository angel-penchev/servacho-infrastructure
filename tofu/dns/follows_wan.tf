# Records that point at the home and follow its active WAN: wan-dns on the root
# plane (docs/wan-dns.md) keeps their address on the active WAN, and a new one
# starts on WAN1. Keyed "<zone>/<key>". Cloudflare's free plan allows 100
# characters in a comment, the " [follows-wan]" the module appends included.
locals {
  wan1_address = "46.10.181.183"

  follows_wan = {
    # The WireGuard server's peers connect to this name (unifi/vpn.tf). DNS
    # only: Cloudflare's proxy doesn't carry UDP. The server listens on WAN1
    # only, so while WAN2 is active the name leads to no WireGuard server.
    "penchev.dev/vpn" = { name = "vpn.penchev.dev", ttl = 60, comment = "StKr WireGuard Server on the servacho gateway; UDP 51820, WAN1 only." }

    # The owner's vault, through the ingress VM (docs/vaultwarden.md). The
    # gateway forwards 80 and 443 on both WANs (unifi/port_forwards.tf). No
    # AAAA: a port forward is IPv4 only.
    "penchev.dev/bitwarden" = { name = "bitwarden.penchev.dev", ttl = 60, comment = "Vaultwarden on VM 4021, through the ingress VM." }

    # The owner's Minecraft server (docs/minecraft.md). The gateway forwards
    # TCP 25565 on both WANs. No AAAA: a port forward is IPv4 only.
    "penchev.dev/mc" = { name = "mc.penchev.dev", ttl = 60, comment = "Minecraft server on VM 4032; TCP 25565." }
  }
}
