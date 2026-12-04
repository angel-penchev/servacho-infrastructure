# One custom zone for each tenant network, and the flows that cross it
# (docs/tenant-zones.md, #104). A custom zone is blocked to and from every
# other zone, except to External and Gateway and from Gateway, so each flow
# below is the only way across. The ingress VM's policies to the tenants are in ingress.tf.
#
# Every policy declares enabled = true. The provider keeps the controller's
# value when it is not set, so a policy the controller pauses would stay
# paused with no diff in the plan.
#
# Neither unifi_network.qoax_community_vps nor sugaming_vps may declare
# firewall_zone_id: the network and the zone both write the membership, and
# the two would fight.

data "unifi_firewall_zone" "vpn" {
  name = "Vpn"
}

resource "unifi_firewall_zone" "qoax" {
  name = "Qoax"

  network_ids = [
    unifi_network.qoax_community_vps.id
  ]

  # Each create takes its network out of Internal. One at a time, so the
  # controller never has two changes to Internal's list in flight.
  depends_on = [unifi_firewall_zone.sugaming]
}

resource "unifi_firewall_zone" "sugaming" {
  name = "SUGAMING"

  network_ids = [
    unifi_network.sugaming_vps.id
  ]
}

locals {
  tenant_zones = {
    qoax = {
      label   = "Qoax"
      zone_id = unifi_firewall_zone.qoax.id
      network = unifi_network.qoax_community_vps
      plane   = unifi_client.qoax_community_management_plane.fixed_ip
    }
    sugaming = {
      label   = "SUGAMING"
      zone_id = unifi_firewall_zone.sugaming.id
      network = unifi_network.sugaming_vps
      plane   = unifi_client.sugaming_management_plane.fixed_ip
    }
  }

  # The admins' networks, as in nixos/admin-sources.nix: Main, and every
  # remote-access server (vpn.tf). Teleport is not a network, so the Zones
  # page lists only OpenVPN and WireGuard in Vpn. The gateway still applies
  # the Vpn zone's policies to Teleport clients, so the vpn source covers
  # Teleport too (docs/tenant-zones.md).
  tenant_admin_sources = {
    main = {
      label           = "Main"
      zone_id         = data.unifi_firewall_zone.internal.id
      matching_target = "NETWORK"
      network_ids     = [unifi_network.main.id]
    }
    vpn = {
      label           = "Vpn"
      zone_id         = data.unifi_firewall_zone.vpn.id
      matching_target = "ANY"
      network_ids     = null
    }
  }

  # Ontime on qoax-broadcast, for Bitfocus Companion at the venue
  # (qoax-infrastructure docs/qoax-broadcast.md). The address is the host's
  # static one from qoax-infrastructure.
  qoax_ontime = {
    address = "192.168.10.24"
    port    = "4001"
  }
}

# The root plane deploys each tenant plane and unseals its OpenBao over SSH
# (scripts/lib/tenant-plane.sh), on every apply and every 30 minutes. The
# whole network, not only the plane's .15: a new or replaced plane VM is
# installed at the address its installer gets from DHCP.
resource "unifi_firewall_policy" "tenant_from_root_plane" {
  for_each = local.tenant_zones

  name                 = "Allow root plane to ${each.value.label}"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = data.unifi_firewall_zone.internal.id
    matching_target = "IP"
    ips             = [unifi_client.servacho_management_plane.fixed_ip]
  }

  destination = {
    zone_id            = each.value.zone_id
    matching_target    = "NETWORK"
    network_ids        = [each.value.network.id]
    port_matching_type = "SPECIFIC"
    port               = "22"
  }
}

# Each plane's OpenTofu manages its pool through the Proxmox API. The
# provider has no ssh block, so 22 on the node stays closed.
resource "unifi_firewall_policy" "tenant_plane_to_proxmox" {
  for_each = local.tenant_zones

  name                 = "Allow ${each.value.label} plane to Proxmox"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = each.value.zone_id
    matching_target = "IP"
    ips             = [each.value.plane]
  }

  destination = {
    zone_id            = data.unifi_firewall_zone.internal.id
    matching_target    = "IP"
    ips                = [unifi_client.servacho_gosho.fixed_ip]
    port_matching_type = "SPECIFIC"
    port               = "8006"
  }
}

# Qoax's plane deploys its hosts on Qoax Public Servers, and installs new ones
# at their DHCP addresses, so the whole network.
resource "unifi_firewall_policy" "qoax_plane_to_qoax_public_servers" {
  name                 = "Allow Qoax plane to Qoax Public Servers"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = unifi_firewall_zone.qoax.id
    matching_target = "IP"
    ips             = [local.tenant_zones.qoax.plane]
  }

  destination = {
    zone_id            = unifi_firewall_zone.dmz.id
    matching_target    = "NETWORK"
    network_ids        = [unifi_network.qoax_public_servers.id]
    port_matching_type = "SPECIFIC"
    port               = "22"
  }
}

# Each tenant host decides which admin keys and sources it accepts. The
# gateway only keeps every other port closed to the admins' networks.
resource "unifi_firewall_policy" "tenant_admin_ssh" {
  for_each = {
    for pair in setproduct(keys(local.tenant_admin_sources), keys(local.tenant_zones)) :
    "${pair[0]}-${pair[1]}" => {
      source = local.tenant_admin_sources[pair[0]]
      tenant = local.tenant_zones[pair[1]]
    }
  }

  name                 = "Allow ${each.value.source.label} SSH to ${each.value.tenant.label}"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = each.value.source.zone_id
    matching_target = each.value.source.matching_target
    network_ids     = each.value.source.network_ids
  }

  destination = {
    zone_id            = each.value.tenant.zone_id
    matching_target    = "ANY"
    port_matching_type = "SPECIFIC"
    port               = "22"
  }
}

resource "unifi_firewall_policy" "qoax_ontime" {
  for_each = local.tenant_admin_sources

  name                 = "Allow ${each.value.label} to Ontime"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = each.value.zone_id
    matching_target = each.value.matching_target
    network_ids     = each.value.network_ids
  }

  destination = {
    zone_id            = unifi_firewall_zone.qoax.id
    matching_target    = "IP"
    ips                = [local.qoax_ontime.address]
    port_matching_type = "SPECIFIC"
    port               = local.qoax_ontime.port
  }
}
