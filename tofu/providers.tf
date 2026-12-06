terraform {
  backend "local" {
    path = "/var/lib/opentofu/servacho-infrastructure.tfstate"
  }

  required_providers {
    unifi = {
      source  = "ubiquiti-community/unifi"
      version = "~> 0.65.0"
    }
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.69.0"
    }
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.11.0"
    }
    # For the nixos-anywhere modules in nixos_management_plane.tf: nix-build is
    # an external data source, nixos-rebuild a null_resource.
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
    # The organisations' plane deploy keys (organisation/plane.tf).
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.1"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.26.0"
    }
  }
}

provider "vault" {
  address = "http://127.0.0.1:8200"
}

# TODO(vault): every `data "vault_kv_secret_v2"` below is deprecated by hashicorp/vault
# v5.x in favour of the ephemeral `vault_kv_secret_v2` resource. unifi_radius_user has no
# write-only password, so radius_users cannot move; the migration of the other secrets
# is planned in docs/unifi-manual-vs-tofu.md §15.1.
data "vault_kv_secret_v2" "proxmox_credentials" {
  mount = "secret"
  name  = "proxmox"
}

provider "proxmox" {
  endpoint  = "https://192.168.5.10:8006/"
  api_token = data.vault_kv_secret_v2.proxmox_credentials.data["api_token"]
  insecure  = true
}

# DNS Edit and Single Redirect Edit on penchev.dev in Angel.penchev.tsb@gmail.com's
# Account (docs/dns.md).
data "vault_kv_secret_v2" "cloudflare" {
  mount = "secret"
  name  = "cloudflare"
}

provider "cloudflare" {
  api_token = data.vault_kv_secret_v2.cloudflare.data["api_token"]
}

data "vault_kv_secret_v2" "unifi_credentials" {
  mount = "secret"
  name  = "unifi"
}

provider "unifi" {
  username       = data.vault_kv_secret_v2.unifi_credentials.data["username"]
  password       = data.vault_kv_secret_v2.unifi_credentials.data["password"]
  api_url        = "https://192.168.1.1"
  allow_insecure = true
}

data "vault_kv_secret_v2" "radius_profile" {
  mount = "secret"
  name  = "unifi/radius/profile"
}

data "vault_kv_secret_v2" "radius_users" {
  mount = "secret"
  name  = "unifi/radius/users"
}

data "vault_kv_secret_v2" "wlan_passphrases" {
  mount = "secret"
  name  = "unifi/wlan/passphrases"
}

data "vault_kv_secret_v2" "wireguard_server" {
  mount = "secret"
  name  = "unifi/vpn/wireguard"
}
