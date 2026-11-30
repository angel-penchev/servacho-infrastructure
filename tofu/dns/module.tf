# penchev.dev on Cloudflare, in Angel.penchev.tsb@gmail.com's Account
# (docs/dns.md). Every record in the zone is here: change records here, not in
# the dashboard. Names are the full names Cloudflare returns, and TXT contents
# are unquoted, as Cloudflare returns them for this zone, so a plan of the live
# zone is empty.

terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.26.0"
    }
  }
}

output "zone_ids" {
  description = "Zone IDs by zone name, for wan-dns (../dns_module.tf) and the import blocks."
  value       = local.zone_ids
}
