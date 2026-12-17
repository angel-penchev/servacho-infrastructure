# The SUGAMING management plane: OpenTofu, OpenBao and the runner for the
# SUGAMING tenant, on its VPS network. Installed from
# images/installer.nix and deployed by tofu/organisation/plane.tf; the
# VM's hardware and disk layout come from infrastructure-reusables.
{ ... }:
{
  # Keeps the SUGAMING account's [follows-wan] records on the active WAN
  # (docs/wan-dns.md).
  servacho.wanDns.enable = true;

  networking.hostName = "sugaming-management-plane";

  servacho.managementPlane = {
    enable = true;
    # A management plane takes .15 of its VLAN. VLAN 13 is a /24
    # (tofu/unifi/networks.tf); id rule: 13 + 015 = VM 13015.
    network = {
      address = "192.168.13.15";
      prefixLength = 24;
      gateway = "192.168.13.1";
    };
    # Ephemeral, it registers before every job, so its token file holds a
    # fine-grained PAT placed by hand (docs/tenant-management-planes.md), not
    # the registration token the root plane would mint.
    runner = {
      enable = true;
      ephemeral = true;
      url = "https://github.com/SUGAMING-club/sugaming-infrastructure";
      labels = [ "sugaming-management-plane" ];
    };
  };

  # The same key the root plane deploys with, as on the installer it starts
  # from, and the administrators' workstations. A tenant plane has no other
  # user, so administrators log in as root.
  users.users.root.openssh.authorizedKeys.keyFiles = [
    ./servacho-managment-plane/deploy-key.pub
    ../keys/servacho.pub
  ];

  # sshd is open to every source. The root plane deploys this host and
  # unseals its OpenBao over SSH, so a list must keep 192.168.5.15.
  servacho.ssh.sources = "any";

  system.stateVersion = "26.05";
}
