# minecraft: the owner's Minecraft server for at most 10 players, public as
# mc.penchev.dev (docs/minecraft.md). Its host is ../nixos/hosts/minecraft/.
# It belongs to no organisation, so to no pool.
#
# The VM holds the only live copy of the world. A plan that replaces or
# destroys module.minecraft's VM, or its terraform_data.installation, must not
# be applied until a fresh restic snapshot exists and a restore from it is
# checked from the root plane (docs/minecraft.md, "Replacing the VM").
# terraform_data.minecraft_reinstall_guard below makes such a plan fail.

# The R2 keys and the restic repository's password.
data "vault_kv_secret_v2" "minecraft" {
  mount = "secret"
  name  = "minecraft"
}

# VM id rule as for the planes: VLAN 4 followed by the zero-padded last octet.
module "minecraft" {
  source = "github.com/angel-penchev/infrastructure-reusables//tofu/modules/nixos-vm?ref=v0.13.0"

  name      = "minecraft"
  node_name = "Servacho-Gosho"
  vm_id     = 4032
  tags      = ["nixos", "minecraft"]
  vlan_id   = 4
  cores     = 4
  # No AVX-512. With it, the JDK uses its vectorised Base64 decoder, which had
  # a heap overflow (CVE-2026-114938).
  cpu_type = "x86-64-v3"
  # No balloon, so no memory_floating. The JVM touches its whole heap at start
  # and never gives it back, so the host could reclaim nothing.
  memory           = 6144
  disk_size        = 64
  installer_iso_id = local.plane_tools.installer_iso_id
  flake            = local.nixos_flake
  host             = "minecraft"
  address          = jsondecode(file("${local.nixos_flake}/hosts/minecraft/vm.json")).address
  ssh_private_key  = data.vault_kv_secret_v2.management_plane_ssh.data["private_key"]

  # Written only at install, 0600 root, with no newline added. A change in
  # OpenBao never reaches the installed host: rotate a secret by hand on the
  # host, never by a reinstall (docs/minecraft.md, "Secrets"). restic-env stays
  # in KEY=value lines, which systemd and the restic-minecraft wrapper read.
  extra_files = {
    "/var/lib/secrets/minecraft/restic-password" = data.vault_kv_secret_v2.minecraft.data["restic_password"]
    "/var/lib/secrets/minecraft/restic-env" = join("", [
      "AWS_ACCESS_KEY_ID=${data.vault_kv_secret_v2.minecraft.data["r2_access_key_id"]}\n",
      "AWS_SECRET_ACCESS_KEY=${data.vault_kv_secret_v2.minecraft.data["r2_secret_access_key"]}\n",
    ])
  }
}

# installation_id changes exactly when the VM is created, replaced or
# installed again. A plan that does that to the VM also replaces this
# resource, and prevent_destroy makes the plan fail. To replace the VM on
# purpose, remove prevent_destroy in that pull request, after the steps in
# docs/minecraft.md, "Replacing the VM". Put it back in the next one.
resource "terraform_data" "minecraft_reinstall_guard" {
  triggers_replace = module.minecraft.installation_id

  lifecycle {
    prevent_destroy = true
  }
}
