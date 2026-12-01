# penchev.dev on Cloudflare, in Angel.penchev.tsb@gmail.com's Account
# (docs/dns.md), through infrastructure-reusables' cloudflare-dns module. Every
# record in the zone is here: change records here, not in the dashboard. TXT
# contents are unquoted, as Cloudflare returns them for this zone.

terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.26.0"
    }
    vault = {
      source = "hashicorp/vault"
    }
  }
}

output "zone_ids" {
  description = "Zone IDs by zone name."
  value       = local.zone_ids
}
