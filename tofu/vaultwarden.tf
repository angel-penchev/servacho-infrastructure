# vaultwarden: the owner's password vault, Vaultwarden behind nginx for
# bitwarden.penchev.dev (docs/vaultwarden.md). Its host is
# ../nixos/hosts/vaultwarden/, its route nixos/hosts/ingress/tenants.json. It
# belongs to no organisation, so to no pool.
#
# The VM holds the only live copy of the vault. A plan that replaces or
# destroys module.vaultwarden's VM, or its terraform_data.installation, must
# not be applied until a fresh restic snapshot exists and a restore from it
# is checked from the root plane (docs/vaultwarden.md, "Replacing the VM").
# terraform_data.vaultwarden_reinstall_guard below makes such a plan fail.

# The R2 keys and the restic repository's password.
data "vault_kv_secret_v2" "vaultwarden" {
  mount = "secret"
  name  = "vaultwarden"
}

# VM id rule as for the planes: VLAN 4 followed by the zero-padded last octet.
# Vaultwarden, nginx and a nightly restic run fit in what ingress has.
module "vaultwarden" {
  source = "github.com/angel-penchev/infrastructure-reusables//tofu/modules/nixos-vm?ref=v0.13.0"

  name             = "vaultwarden"
  node_name        = "Servacho-Gosho"
  vm_id            = 4021
  tags             = ["nixos", "vaultwarden"]
  vlan_id          = 4
  cores            = 1
  memory           = 1024
  memory_floating  = 512
  disk_size        = 16
  installer_iso_id = local.plane_tools.installer_iso_id
  flake            = local.nixos_flake
  host             = "vaultwarden"
  address          = jsondecode(file("${local.nixos_flake}/hosts/vaultwarden/vm.json")).address
  ssh_private_key  = data.vault_kv_secret_v2.management_plane_ssh.data["private_key"]

  # Written only at install, 0600 root, with no newline added. A change in
  # OpenBao never reaches the installed host: rotate a secret by hand on the
  # host, never by a reinstall (docs/vaultwarden.md). restic-env stays in
  # KEY=value lines, which systemd and the restic-vaultwarden wrapper read.
  extra_files = {
    "/var/lib/secrets/vaultwarden/restic-password" = data.vault_kv_secret_v2.vaultwarden.data["restic_password"]
    "/var/lib/secrets/vaultwarden/restic-env" = join("", [
      "AWS_ACCESS_KEY_ID=${data.vault_kv_secret_v2.vaultwarden.data["r2_access_key_id"]}\n",
      "AWS_SECRET_ACCESS_KEY=${data.vault_kv_secret_v2.vaultwarden.data["r2_secret_access_key"]}\n",
    ])
  }
}

# installation_id changes exactly when the VM is created, replaced or
# installed again. A plan that does that to the VM also replaces this
# resource, and prevent_destroy makes the plan fail. To replace the VM on
# purpose, remove prevent_destroy in that pull request, after the steps in
# docs/vaultwarden.md, "Replacing the VM". Put it back in the next one.
resource "terraform_data" "vaultwarden_reinstall_guard" {
  triggers_replace = module.vaultwarden.installation_id

  lifecycle {
    prevent_destroy = true
  }
}
