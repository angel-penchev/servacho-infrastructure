# The Qoax management plane: OpenTofu, OpenBao and the runner for
# the qoax tenant, on the qoax VPS network. Installed from
# images/installer.nix and deployed by tofu/organisation/plane.tf; the
# VM's hardware and disk layout come from infrastructure-reusables.
{ ... }:
{
  # Keeps the Quackstack zones' [follows-wan] records on the active WAN (docs/wan-dns.md).
  servacho.wanDns.enable = true;

  networking.hostName = "qoax-community-management-plane";

  servacho.managementPlane = {
    enable = true;
    # A management plane takes .15 of its VLAN. VLAN 10 is a /23
    # (tofu/unifi/networks.tf); id rule: 10 + 015 = VM 10015.
    network = {
      address = "192.168.10.15";
      prefixLength = 23;
      gateway = "192.168.10.1";
    };
    # Applies qoax-community/qoax-infrastructure, one job per registration.
    # Ephemeral, it registers before every job, so its token file holds a
    # fine-grained PAT placed by hand (docs/tenant-management-planes.md), not
    # the registration token the root plane would mint.
    runner = {
      enable = true;
      ephemeral = true;
      url = "https://github.com/qoax-community/qoax-infrastructure";
      labels = [ "qoax-community-management-plane" ];
    };
  };

  # The same key the root plane deploys with, as on the installer it starts
  # from, and the administrators' workstations. A tenant plane has no other
  # user, so administrators log in as root.
  users.users.root.openssh.authorizedKeys.keyFiles = [
    ../servacho-managment-plane/deploy-key.pub
    ../../keys/servacho.pub
  ];

  # sshd is open to every source. The root plane deploys this host and
  # unseals its OpenBao over SSH, so a list must keep 192.168.5.15.
  servacho.ssh.sources = "any";

  system.stateVersion = "26.05";
}
