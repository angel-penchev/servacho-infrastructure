# Redirects Cloudflare answers itself, before any origin. A zone has one
# ruleset per phase, so every redirect in the zone is a rule here; its host
# needs a proxied record in penchev_dev.tf, or the request never reaches
# Cloudflare. Each target is fixed: every path goes to the same page.

resource "cloudflare_ruleset" "penchev_dev_redirects" {
  zone_id = local.zone_ids["penchev.dev"]
  name    = "penchev.dev redirects"
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"

  rules = [
    {
      ref         = "github_profile"
      description = "penchev.dev and www.penchev.dev to Angel Penchev's GitHub profile."
      expression  = "(http.host in {\"penchev.dev\" \"www.penchev.dev\"})"
      action      = "redirect"
      action_parameters = {
        from_value = {
          status_code           = 301
          target_url            = { value = "https://github.com/angel-penchev" }
          preserve_query_string = false
        }
      }
    },
    {
      ref         = "eleggo"
      description = "eleggo.penchev.dev to the eleggo repository."
      expression  = "(http.host eq \"eleggo.penchev.dev\")"
      action      = "redirect"
      action_parameters = {
        from_value = {
          status_code           = 301
          target_url            = { value = "https://github.com/braind3d/eleggo" }
          preserve_query_string = false
        }
      }
    },
  ]
}
