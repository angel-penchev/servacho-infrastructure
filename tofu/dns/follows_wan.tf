# Records that point at the home and follow its active WAN. wan-dns on the
# root plane (docs/wan-dns.md) moves every A record whose comment carries the
# marker to the address the plane reaches the internet from, so the address is
# ignored here; a new one starts on WAN1.
locals {
  follows_wan_marker = "[follows-wan]"
  wan1_address       = "46.10.181.183"

  # Cloudflare's free plan takes at most 100 characters in a record's comment,
  # the marker included.
  follows_wan = {
    # The WireGuard server's peers connect to this name (unifi/vpn.tf). DNS
    # only: Cloudflare's proxy doesn't carry UDP. The server listens on WAN1
    # only, so while WAN2 is active the name leads to no WireGuard server.
    "penchev.dev/vpn" = { name = "vpn.penchev.dev", ttl = 60, comment = "StKr WireGuard Server on the servacho gateway; UDP 51820, WAN1 only." }
  }
}

resource "cloudflare_dns_record" "follows_wan" {
  for_each = local.follows_wan

  zone_id = local.zone_ids[split("/", each.key)[0]]
  name    = each.value.name
  type    = "A"
  content = local.wan1_address
  ttl     = each.value.ttl
  proxied = false
  comment = "${each.value.comment} ${local.follows_wan_marker}"

  lifecycle {
    ignore_changes = [content]
  }
}
