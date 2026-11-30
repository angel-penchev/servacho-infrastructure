locals {
  zone_ids = {
    "penchev.dev" = "f5b61c82268decf47db718e51dc1f28b"
  }
}

module "records" {
  source = "github.com/angel-penchev/infrastructure-reusables//tofu/modules/cloudflare-dns?ref=v0.12.0"

  zone_ids    = local.zone_ids
  default_ttl = 3600
  records = {
    "penchev.dev" = local.penchev_dev_records
  }
  wan_address = local.wan1_address
  follows_wan = local.follows_wan
}
