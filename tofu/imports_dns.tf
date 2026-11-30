# Adopts the penchev.dev records that exist in Cloudflare outside the state
# (docs/dns.md). Delete this file after the apply that imports them.

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/admin_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/d83c9b601a6b048c7966f553c4a60159"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/api_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/62fe6cc4fb98a32e8e497265cec7129d"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/bitwarden_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/ab0b32c3ed7023ff3000b7b263eb6082"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/eleggo_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/4106ebfa99d8a44c862caa49024760f7"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/email_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/c0f5627ac3b31efb656794424318cfd2"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/mc_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/70a6d9439c9181c5325a8170de323056"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/os_homework_ollama_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/c0cd80f227e722e3ad7d41eff514b901"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/apex_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/a0fee844ff9958b5e420180b3d7c8e86"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.follows_wan["penchev.dev/vpn"]
  id = "f5b61c82268decf47db718e51dc1f28b/dceb9a3bef21cf228307368c296ca840"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_admin_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/252aa89d706eb57e36a90c24b073203d"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_api_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/41dbc3460c4c9b7bd7f9bf1c239a4951"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_bitwarden_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/ca42193ec6b9ea96882a8ee18aa8ed2f"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_eleggo_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/af28eca578628494bfef86775f536f31"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_email_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/728a7cccf8170042a03d853911cf81a1"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_a"]
  id = "f5b61c82268decf47db718e51dc1f28b/15cad401b2aac0e0991ad04d6dde290c"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/admin_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/5a1c8ca51682f628c084e5777c073fe1"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/api_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/04c00d5c12866f9cd34d241613b0c0ad"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/bitwarden_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/2167256242f7fb365aea5df030a9e2ed"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/eleggo_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/9c4c24710f8ceb703ff90fa201272197"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/email_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/6c4b234119378b1262fa0cf4d08b5c47"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/apex_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/d03ab62f97469ee5c13ca9ba7193ff4a"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_admin_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/fc85f02bc49e6ae43786fe87fe53a7bc"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_api_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/54c869162fbf6c696fd14cd3a71ef0b7"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_bitwarden_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/8d1b1a1d38dce36e79cf8ab161602de1"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_eleggo_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/335fe20f7c827da9c77dc83c58f48d85"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_email_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/dd12c21d118289968f70dbfc6182abf8"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/www_aaaa"]
  id = "f5b61c82268decf47db718e51dc1f28b/44f259bc1b552e935860a470ec227ef3"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/apex_mx"]
  id = "f5b61c82268decf47db718e51dc1f28b/78fd09976d2f8a8659105bf03a788002"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/dmarc"]
  id = "f5b61c82268decf47db718e51dc1f28b/777f479f249d12636d69280e3f400b20"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/google_dkim"]
  id = "f5b61c82268decf47db718e51dc1f28b/cb440044f2a7d3ef96935c8b5475b8b3"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/apex_spf"]
  id = "f5b61c82268decf47db718e51dc1f28b/efd585e91258a87ba6e37c246ab6ad5d"
}

import {
  to = module.dns.module.records.cloudflare_dns_record.this["penchev.dev/apex_google_site"]
  id = "f5b61c82268decf47db718e51dc1f28b/d717724b35715103796bdb1422e2281b"
}
