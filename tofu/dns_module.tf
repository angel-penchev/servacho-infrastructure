module "dns" {
  source = "./dns"
}

# What wan-dns on this plane reads (dns/follows_wan.tf): the zones to search
# for marked records, since the Cloudflare token can't list them, and a
# policy for its OpenBao token, which reads that and the token alone.
resource "vault_kv_secret_v2" "cloudflare_zones" {
  mount     = "secret"
  name      = "cloudflare-zones"
  data_json = jsonencode(module.dns.zone_ids)
}

resource "vault_policy" "wan_dns" {
  name   = "wan-dns"
  policy = <<-EOT
    path "secret/data/cloudflare" {
      capabilities = ["read"]
    }
    path "secret/data/cloudflare-zones" {
      capabilities = ["read"]
    }
  EOT
}
