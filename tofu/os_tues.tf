# os-tues: the machine TUES' operating systems class works on, one account per
# student, reached over SSH as <student>@vm.os.tues.qo.ax (docs/os-tues.md).
# A NixOS VM on Public Servers, installed and deployed like an organisation's
# plane by infrastructure-reusables' nixos-vm; its host is
# ../nixos/hosts/os-tues/. The port forward is in unifi/port_forwards.tf, the
# DNS record in qoax-infrastructure. The students' accounts are not
# infrastructure: .github/workflows/os-tues-students.yaml makes them from a
# sigma export.

# VM id rule as for the planes: VLAN 4 followed by the zero-padded last octet.
module "os_tues" {
  source = "github.com/angel-penchev/infrastructure-reusables//tofu/modules/nixos-vm?ref=v0.13.0"

  name             = "os-tues"
  node_name        = "Servacho-Gosho"
  vm_id            = 4031
  tags             = ["nixos", "os-tues"]
  vlan_id          = 4
  cores            = 4
  memory           = 4096 # For heavier classroom use, restore the 6 GiB ceiling (docs/os-tues.md).
  disk_size        = 64
  data_disks       = [{ size = 64 }]
  installer_iso_id = local.plane_tools.installer_iso_id
  flake            = local.nixos_flake
  host             = "os-tues"
  address          = "192.168.4.31"
  ssh_private_key  = data.vault_kv_secret_v2.management_plane_ssh.data["private_key"]
}
