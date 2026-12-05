# The ingress VM's policies from Dmz to its tenants' zones (docs/ingress.md).
# Unlike the rest of this module, they are not made in the UI first: the apply
# creates them from nixos/hosts/ingress/tenants.json.

locals {
  ingress_vm = jsondecode(file("${path.module}/../../nixos/hosts/ingress/vm.json"))

  ingress_tenants = jsondecode(file("${path.module}/../../nixos/hosts/ingress/tenants.json"))

  # The networks a tenant's servers may be on, but for the VM's own, each with
  # its zone, which the tenant's policy opens. One added here needs its
  # plane's reservation in ingress_not_servers. Never Qoax Public Servers: it
  # is in Dmz, and the gateway blocks traffic between two Dmz networks. The
  # zones are names, not ids, so that the checks know them at plan time.
  ingress_routed_networks = [
    { network = unifi_network.private_servers, zone = data.unifi_firewall_zone.internal.name },
    { network = unifi_network.qoax_community_vps, zone = unifi_firewall_zone.qoax.name },
    { network = unifi_network.sugaming_vps, zone = unifi_firewall_zone.sugaming.name },
  ]

  ingress_zone_ids = {
    (data.unifi_firewall_zone.internal.name) = data.unifi_firewall_zone.internal.id
    (unifi_firewall_zone.qoax.name)          = unifi_firewall_zone.qoax.id
    (unifi_firewall_zone.sugaming.name)      = unifi_firewall_zone.sugaming.id
  }

  # The VM's own network too: it needs no policy.
  ingress_server_networks = concat(
    [unifi_network.public_servers],
    local.ingress_routed_networks[*].network,
  )

  # Never a tenant's server: the VM, any gateway (the UniFi console) and the
  # infrastructure hosts in clients.tf, which an entry would publish by name.
  ingress_not_servers = concat(
    [local.ingress_vm.address],
    [
      for network in concat(local.ingress_server_networks, [
        unifi_network.default,
        unifi_network.unifi_devices,
        unifi_network.main,
        unifi_network.guest,
        unifi_network.iot,
        unifi_network.qoax_public_servers,
      ]) : split("/", network.subnet)[0]
    ],
    # A reservation cleared in the UI is mirrored with fixed_ip = "".
    compact([
      unifi_client.servacho_gosho.fixed_ip,
      unifi_client.servacho_management_plane.fixed_ip,
      unifi_client.qoax_community_management_plane.fixed_ip,
      unifi_client.sugaming_management_plane.fixed_ip,
      unifi_client.jetkvm_servacho_gosho.fixed_ip,
      unifi_client.jetkvm_michelangelo.fixed_ip,
    ]),
  )

  ingress_misplaced = distinct(flatten([
    for tenant, t in local.ingress_tenants : [
      for server in concat(t.https, try(t.http, [])) : "${tenant}: ${server}"
      if contains(local.ingress_not_servers, split(":", server)[0]) || !anytrue([
        for network in local.ingress_server_networks : cidrcontains(network.subnet, split(":", server)[0])
      ])
    ]
  ]))

  # Servers on Public Servers share the VM's network, so need no policy. A
  # server on no routed network gets no zone, and ingress_misplaced refuses it.
  ingress_servers = {
    for tenant, t in local.ingress_tenants : tenant => [
      for server in concat(t.https, try(t.http, [])) : {
        address = split(":", server)[0]
        port    = tonumber(split(":", server)[1])
        zone = one([
          for n in local.ingress_routed_networks : n.zone
          if cidrcontains(n.network.subnet, split(":", server)[0])
        ])
      }
      if !cidrcontains(unifi_network.public_servers.subnet, split(":", server)[0])
    ]
  }

  # A policy has one destination zone, so one tenant's policy cannot reach
  # two of them.
  ingress_zone_split = [
    for tenant, servers in local.ingress_servers : "${tenant}: ${join(", ", distinct(compact(servers[*].zone)))}"
    if length(distinct(compact(servers[*].zone))) > 1
  ]
}

# Only this module knows the networks and reserved hosts, so haproxy.nix
# refuses just the VM and its gateway. Preconditions on the policies would
# skip the servers they leave out and an empty tenants.json, and a check
# block would only warn.
resource "terraform_data" "ingress_checks" {
  lifecycle {
    precondition {
      condition = (
        "${local.ingress_vm.gateway}/${local.ingress_vm.prefix_length}" == unifi_network.public_servers.subnet &&
        cidrcontains(unifi_network.public_servers.subnet, local.ingress_vm.address)
      )
      error_message = "nixos/hosts/ingress/vm.json puts the VM at ${local.ingress_vm.address}/${local.ingress_vm.prefix_length} through ${local.ingress_vm.gateway}: it belongs on Public Servers (${unifi_network.public_servers.subnet}), the Dmz network the ingress policies name as their source."
    }

    precondition {
      condition     = length(local.ingress_misplaced) == 0
      error_message = "nixos/hosts/ingress/tenants.json (docs/ingress.md): a tenant's servers may be on ${join(", ", local.ingress_server_networks[*].name)}, but not at the VM's own address, a network's gateway or an infrastructure host reserved in tofu/unifi/clients.tf. Refused: ${join("; ", local.ingress_misplaced)}."
    }

    precondition {
      condition     = length(local.ingress_zone_split) == 0
      error_message = "nixos/hosts/ingress/tenants.json (docs/ingress.md): the servers of one tenant that need a policy must all be in one zone, because the tenant's policy has one destination zone. Refused: ${join("; ", local.ingress_zone_split)}."
    }
  }
}

# Each of a tenant's ports is open on each of its addresses.
resource "unifi_firewall_policy" "ingress" {
  for_each = {
    for tenant, servers in local.ingress_servers : tenant => servers
    if length(servers) > 0
  }

  name                 = "Allow ingress to ${each.key}"
  action               = "ALLOW"
  enabled              = true
  ip_version           = "IPV4"
  protocol             = "tcp"
  create_allow_respond = true
  logging              = false

  source = {
    zone_id         = unifi_firewall_zone.dmz.id
    matching_target = "IP"
    ips             = [local.ingress_vm.address]
  }

  destination = {
    zone_id            = local.ingress_zone_ids[coalesce(each.value[0].zone, data.unifi_firewall_zone.internal.name)]
    matching_target    = "IP"
    ips                = sort(distinct(each.value[*].address))
    port_matching_type = "SPECIFIC"
    # In numeric order, 80 before 443.
    port = join(",", [
      for port in sort(distinct([for s in each.value : format("%05d", s.port)])) : tostring(tonumber(port))
    ])
  }
}
