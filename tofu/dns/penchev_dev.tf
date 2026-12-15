locals {
  penchev_dev_records = merge(
    {
      # 192.0.2.1 is a documentation address: Cloudflare answers these names
      # itself and never connects to it (redirects.tf).
      apex_a   = { type = "A", name = "penchev.dev", content = "192.0.2.1", ttl = 1, proxied = true, comment = "Redirected to GitHub by Cloudflare (dns/redirects.tf); proxied for the redirect to run." }
      www_a    = { type = "A", name = "www.penchev.dev", content = "192.0.2.1", ttl = 1, proxied = true, comment = "Redirected to GitHub by Cloudflare (dns/redirects.tf); proxied for the redirect to run." }
      eleggo_a = { type = "A", name = "eleggo.penchev.dev", content = "192.0.2.1", ttl = 1, proxied = true, comment = "Redirected to GitHub by Cloudflare (dns/redirects.tf); proxied for the redirect to run." }

      # servacho forwards no port for either name (unifi/port_forwards.tf).
      mc_a                 = { type = "A", name = "mc.penchev.dev", content = "46.10.181.183", comment = "servacho's WAN1. servacho forwards no port for it." }
      os_homework_ollama_a = { type = "A", name = "os-homework-ollama.penchev.dev", content = "46.10.181.183", comment = "servacho's WAN1. servacho forwards no port for it." }

      apex_mx          = { type = "MX", name = "penchev.dev", content = "smtp.google.com", priority = 1, comment = "Google Workspace (qo.ax's) receives @penchev.dev mail." }
      apex_spf         = { type = "TXT", name = "penchev.dev", content = "v=spf1 include:_spf.google.com ~all", comment = "SPF: Google Workspace sends @penchev.dev mail." }
      apex_google_site = { type = "TXT", name = "penchev.dev", content = "google-site-verification=fAC25fN8KB1sO0HxrywDkwfHJLNzQUJOrEt8ZLIqxs8", comment = "Google domain verification for qo.ax's Workspace." }
      google_dkim      = { type = "TXT", name = "google._domainkey.penchev.dev", content = "v=DKIM1; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAv60Afjzo+loJIrh8AAw2YCQ9fr3/JCUUUjILXS6Vwrak0Utg5LeHNPuDV6biMvDcSy7iJkjy1ZYqIskYC57y5G78uK1IhQRSlmncBtJJXeEol8eHEEwhB2uR1azxDGW5s8i0JUF9LfLJLpb2n8u/fdboS6TmFI8p39k3nJRO8i1A7m9s07VQilbyqSURcPYdTWrJFwFvga8dDg7OqOogwWny5SQD95vqbDorah0jpof26eiC6EFOg2oJE/fEo5Gwqm/10163+hM6aXdO2KVSbiqL9aRiuSxJF9/NKwhA3DoglcPVpk9a01J8GYa0FxrTYJ6zOJSjTTvRHqC9oUeBZQIDAQAB", comment = "DKIM: Google Workspace's key for @penchev.dev mail." }
      dmarc            = { type = "TXT", name = "_dmarc.penchev.dev", content = "v=DMARC1; p=none", comment = "DMARC: report-only, p=none." }

      # A test custom domain of the QoaxHack development server
      # (qoax-community/qoaxhack, spec part 1, 2.6). It points at the server's
      # Cloudflare for SaaS fallback origin in the qoaxhack.top zone, which is
      # in another Cloudflare account, so it stays DNS only. The TXT record
      # proves to the server that the domain is ours; its token comes from the
      # dashboard's Domains page.
      hack_cname  = { type = "CNAME", name = "hack.penchev.dev", content = "customers-development.qoaxhack.top", ttl = 300, proxied = false, comment = "QoaxHack development: test custom domain (Cloudflare for SaaS fallback origin)." }
      hack_verify = { type = "TXT", name = "_qoaxhack-verify.hack.penchev.dev", content = "qoaxhack-verify=29d288550a672095041cfe4db922aeac", ttl = 300, comment = "QoaxHack development: ownership token for hack.penchev.dev." }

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
