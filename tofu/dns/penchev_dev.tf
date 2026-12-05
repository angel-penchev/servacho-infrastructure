locals {
  droplet_ipv4 = "159.223.120.220"
  droplet_ipv6 = "2604:a880:400:d0::1b8e:1"

  # The names that point at the DigitalOcean droplet "penchev", with what each
  # serves there (angel-penchev/personal-server). They move off it with the
  # droplet's services.
  droplet_names = {
    apex       = { name = "penchev.dev", comment = "personal-server's site on the DigitalOcean droplet penchev." }
    www        = { name = "www.penchev.dev", comment = "personal-server's site on the DigitalOcean droplet penchev." }
    api        = { name = "api.penchev.dev", comment = "personal-server's API on the DigitalOcean droplet penchev." }
    www_api    = { name = "www.api.penchev.dev", comment = "personal-server's API on the DigitalOcean droplet penchev." }
    admin      = { name = "admin.penchev.dev", comment = "On the DigitalOcean droplet penchev (personal-server)." }
    www_admin  = { name = "www.admin.penchev.dev", comment = "On the DigitalOcean droplet penchev (personal-server)." }
    eleggo     = { name = "eleggo.penchev.dev", comment = "On the DigitalOcean droplet penchev (personal-server)." }
    www_eleggo = { name = "www.eleggo.penchev.dev", comment = "On the DigitalOcean droplet penchev (personal-server)." }
    email      = { name = "email.penchev.dev", comment = "Mailu's web pages on the DigitalOcean droplet penchev." }
    www_email  = { name = "www.email.penchev.dev", comment = "Mailu's web pages on the DigitalOcean droplet penchev." }
  }

  penchev_dev_records = merge(
    { for key, n in local.droplet_names : "${key}_a" => { type = "A", name = n.name, content = local.droplet_ipv4, comment = n.comment } },
    { for key, n in local.droplet_names : "${key}_aaaa" => { type = "AAAA", name = n.name, content = local.droplet_ipv6, comment = n.comment } },
    {
      # servacho forwards no port for either name (unifi/port_forwards.tf).
      mc_a                 = { type = "A", name = "mc.penchev.dev", content = "46.10.181.183", comment = "servacho's WAN1. servacho forwards no port for it." }
      os_homework_ollama_a = { type = "A", name = "os-homework-ollama.penchev.dev", content = "46.10.181.183", comment = "servacho's WAN1. servacho forwards no port for it." }

      apex_mx          = { type = "MX", name = "penchev.dev", content = "smtp.google.com", priority = 1, comment = "Google Workspace (qo.ax's) receives @penchev.dev mail." }
      apex_spf         = { type = "TXT", name = "penchev.dev", content = "v=spf1 include:_spf.google.com ~all", comment = "SPF: Google Workspace sends @penchev.dev mail." }
      apex_google_site = { type = "TXT", name = "penchev.dev", content = "google-site-verification=fAC25fN8KB1sO0HxrywDkwfHJLNzQUJOrEt8ZLIqxs8", comment = "Google domain verification for qo.ax's Workspace." }
      google_dkim      = { type = "TXT", name = "google._domainkey.penchev.dev", content = "v=DKIM1; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAv60Afjzo+loJIrh8AAw2YCQ9fr3/JCUUUjILXS6Vwrak0Utg5LeHNPuDV6biMvDcSy7iJkjy1ZYqIskYC57y5G78uK1IhQRSlmncBtJJXeEol8eHEEwhB2uR1azxDGW5s8i0JUF9LfLJLpb2n8u/fdboS6TmFI8p39k3nJRO8i1A7m9s07VQilbyqSURcPYdTWrJFwFvga8dDg7OqOogwWny5SQD95vqbDorah0jpof26eiC6EFOg2oJE/fEo5Gwqm/10163+hM6aXdO2KVSbiqL9aRiuSxJF9/NKwhA3DoglcPVpk9a01J8GYa0FxrTYJ6zOJSjTTvRHqC9oUeBZQIDAQAB", comment = "DKIM: Google Workspace's key for @penchev.dev mail." }
      dmarc            = { type = "TXT", name = "_dmarc.penchev.dev", content = "v=DMARC1; p=none", comment = "DMARC: report-only, p=none." }

      # Only the vaultwarden VM's ACME account gets a certificate for the name
      # (docs/vaultwarden.md, "The certificate").
      bitwarden_caa = {
        type    = "CAA"
        name    = "bitwarden.penchev.dev"
        data    = { flags = 0, tag = "issue", value = "letsencrypt.org; accounturi=https://acme-v02.api.letsencrypt.org/acme/acct/4079749961" }
        comment = "Let's Encrypt, the vaultwarden VM's ACME account only."
      }
    },
  )
}
