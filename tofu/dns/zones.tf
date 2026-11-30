locals {
  zone_ids = {
    "penchev.dev" = "f5b61c82268decf47db718e51dc1f28b"
  }

  zone_records = {
    "penchev.dev" = local.penchev_dev_records
  }

  # Keyed "<zone>/<record>", e.g. "penchev.dev/www_a".
  records = merge([
    for zone, zone_map in local.zone_records : {
      for key, record in zone_map :
      "${zone}/${key}" => merge({ ttl = 3600, proxied = false, priority = null, comment = null }, record, { zone = zone })
    }
  ]...)
}

resource "cloudflare_dns_record" "this" {
  for_each = local.records

  zone_id  = local.zone_ids[each.value.zone]
  name     = each.value.name
  type     = each.value.type
  content  = each.value.content
  ttl      = each.value.ttl
  proxied  = each.value.proxied
  priority = each.value.priority
  comment  = each.value.comment
}
