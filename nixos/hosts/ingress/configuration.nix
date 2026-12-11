# ingress: HAProxy routing 80 and 443 to tenants by name (docs/ingress.md).
{ lib, ... }:
let
  # The one copy of the VM's address, which tofu/ reads too. Moving the VM
  # takes more than an edit of vm.json (docs/ingress.md, Known gaps).
  vm = lib.importJSON ./vm.json;
  # Main and the VPN client subnets.
  internalSources = import ../../admin-sources.nix;
  # The root plane, which deploys the VM, and the administrators' networks.
  sshSources = [ "192.168.5.15" ] ++ internalSources;
in
{
  imports = [ ./haproxy.nix ];

  networking.hostName = "ingress";
  servacho.network = {
    inherit (vm) address gateway;
    prefixLength = vm.prefix_length;
    match.Type = "ether";
  };

  servacho.ssh.sources = sshSources;

  # The forward keeps the visitor's address. NAT loopback keeps it too, so a
  # client on Main or a VPN that opens a tenant's name arrives from its own
  # private address. The exporter on 8405 admits the same sources as SSH.
  networking.firewall.extraInputRules = ''
    tcp dport { 80, 443 } ip saddr { ${lib.concatStringsSep ", " internalSources} } accept
    tcp dport { 80, 443 } ip saddr != { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } accept
    tcp dport 8405 ip saddr { ${lib.concatStringsSep ", " sshSources} } accept
  '';

  users.users.root.openssh.authorizedKeys.keyFiles = [
    ../servacho-managment-plane/deploy-key.pub
    ../../keys/servacho.pub
  ];

  system.stateVersion = "26.05";
}
