# Three remote-access servers, one tunnel subnet each (third octet = order):
#   1. Teleport / WiFiman     192.168.7.1/24   UI-only, FIXME and check below
#   2. StKr OpenVPN Server    192.168.8.1/24   unifi_vpn_server.openvpn
#   3. StKr WireGuard Server  192.168.9.1/24   unifi_vpn_server.wireguard
# All land in the default `Vpn` zone; Vpn -> IoT stays blocked on purpose. WireGuard
# peers are added as devices need them.

# FIXME(unifi): Teleport is a site setting (`/get/setting` key `teleport`:
#   enabled true, subnet_cidr 192.168.7.1/24), not a network. At v0.65.0 the provider
#   can only read it (data source `unifi_teleport`, used by the check below);
#   `unifi_setting` has no `teleport` block. It has no name either, so the "StKr <x>
#   Server" convention cannot apply. It is the admin's current way in -- never touch it.
#   Also UI-only: `magic_site_to_site_vpn` (Site Magic), enabled by default, no tunnels.

# A host whose SSH sources come from nixos/admin-sources.nix lets Teleport users in only
# from Teleport's subnet. Both servacho-infrastructure and qoax-infrastructure can have
# that file. Nothing else here reads the subnet. So a change in the UI would lock
# Teleport users out of SSH on such a host. A failed check is a warning in the plan, not
# an error: the plan and the apply go on.
#
# The data source is outside the check block on purpose. A data source inside a check
# block shows as a read in every plan. The plan would then never say "No changes."
data "unifi_teleport" "default" {}

check "teleport_subnet" {
  assert {
    condition     = data.unifi_teleport.default.subnet_cidr == "192.168.7.1/24"
    error_message = "Teleport's subnet must be 192.168.7.1/24, and the controller reports ${coalesce(data.unifi_teleport.default.subnet_cidr, "none")}. A host whose SSH sources come from nixos/admin-sources.nix lets Teleport users in only from 192.168.7.0/24. Both servacho-infrastructure and qoax-infrastructure can have that file. Until the subnet and that list agree, Teleport users cannot open SSH to such a host. Set the subnet back in the UniFi UI. Or add the new subnet to the list in each repository that has one, then change this check."
  }
}

# Authenticates against the built-in RADIUS profile (users in radius.tf). Certificates,
# DH parameters and the TLS auth key are controller-generated, computed `openvpn.*`.
# The controller accepts only AES_256_CBC or BF_CBC as an explicit cipher, see the
# FIXME on encryption_cipher.
resource "unifi_vpn_server" "openvpn" {
  name             = "StKr OpenVPN Server"
  enabled          = true
  subnet           = "192.168.8.1/24"
  radiusprofile_id = data.unifi_radius_profile.default.id

  wan = {
    interface = "wan"
    ip        = "any"
  }

  # "Auto DNS Server" in the UI: clients get the gateway.
  dns = {
    enabled = false
  }

  openvpn = {
    port = 1194 # UDP
    # FIXME(unifi): CONCESSION for a re-create: a create defaults the cipher to
    #   AES_256_GCM, which the controller rejects (api.err.InvalidValue). The controller
    #   stores AES_256_CBC, so the pin changes nothing on the wire.
    encryption_cipher = "AES_256_CBC"
  }
}

# FIXME(unifi-ui-only): OpenVPN live values without a provider attribute: vpn_protocol
#   "UDP", mss_clamp "auto", interface_mtu_enabled false, openvpn_compression_disabled
#   true, dhcpd_start/stop 192.168.8.2-192.168.8.254. Updates never send them.
#   setting_preference has no attribute either: every create and update sends "manual".

# Key pair: private key in OpenBao secret/unifi/vpn/wireguard (public key
# mmWQkf3mwfZGD0fEHOPuF/YJV6/iBz/358J/FOIEKSw=). The controller refuses to create a
# WireGuard server without a private key, so live was created with this same key
# -- keep the two in step. Each peer below is one device: interface_ip from .9.2 up.
resource "unifi_vpn_server" "wireguard" {
  name    = "StKr WireGuard Server"
  enabled = true
  subnet  = "192.168.9.1/24"

  wan = {
    interface = "wan"
    ip        = "any"
  }

  wireguard = {
    port        = 51820
    private_key = var.wireguard_private_key
  }
}

# The private key stays on the device, so only the public key is here. A new key pair
# means a new public_key here and a new config on the device.
resource "unifi_wireguard_peer" "larpbook_pro" {
  network_id   = unifi_vpn_server.wireguard.id
  name         = "LarpBook Pro"
  interface_ip = "192.168.9.2"
  public_key   = "gVMZ6A0kGDFeL+lX+4FCX4lLAB9WEq7uSzsOzxNICF8="
}
