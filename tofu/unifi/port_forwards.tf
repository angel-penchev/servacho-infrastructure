# Unity Intercom Server, public as intercom.qo.ax (docs/unity-intercom.md).
# Its Pro encryption closes the TCP port, so clients need UDP alone; with
# "Leave TCP Port Open" ticked this would have to be tcp_udp. On both WANs so
# it still answers while the gateway has failed over to WAN2 and the record
# has followed.
resource "unifi_port_forward" "unity_intercom" {
  name     = "Unity Intercom"
  protocol = "udp"

  wan = {
    interface  = "both"
    ip_address = "any"
    port       = "20101"
  }

  forward = {
    ip   = unifi_client.mac4o_mini.fixed_ip
    port = "20101"
  }
}

# os-tues, the operating systems class's machine, as <student>@vm.os.tues.qo.ax
# (docs/os-tues.md). On both WANs, as the intercom, so SSH still answers while
# the gateway has failed over to WAN2 and the record has followed.
resource "unifi_port_forward" "os_tues_ssh" {
  name     = "os-tues SSH"
  protocol = "tcp"

  wan = {
    interface  = "both"
    ip_address = "any"
    port       = "22"
  }

  forward = {
    ip   = "192.168.4.31"
    port = "22"
  }
}

# qoax-broadcast-srt, Qoax's SRT relay, public as srt.qo.ax
# (docs/qoax-broadcast.md in qoax-community/qoax-infrastructure). Qoax sets
# the VM's address in that repository, so a move there must change forward.ip
# here too. SRT uses UDP alone. The forward is on both WANs, as the
# intercom's is. After a failover to WAN2 the record follows, and encoders
# still reach the relay. No source limit, because encoders publish from
# mobile networks and venues whose addresses nobody knows in advance.
resource "unifi_port_forward" "broadcast_srt" {
  name     = "qoax-broadcast SRT"
  protocol = "udp"

  wan = {
    port = "8890"
  }

  forward = {
    ip   = "192.168.12.23"
    port = "8890"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): the controller stores this rule with pfwd_interface "all" and
  #   one destination_ips entry per WAN, because that is how the UI saves "All
  #   WANs". wan.interface accepts only wan, wan2 or both, so the code cannot
  #   declare "all", and an undeclared interface plans a change to null. The
  #   ignore keeps the controller's value. When the provider accepts "all",
  #   declare it and remove the ignore.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}

# One SRT port per camera feed on qoax-broadcast-srt, for encoders that cannot
# send an SRT stream ID, such as the Sony FX30. The relay finds the feed by the
# port: 889N is camN (cam1 to cam6). Qoax's relay
# (qoax-community/qoax-infrastructure) sets the ports, so a change to the
# range there must change it here too. Open from all addresses, as
# broadcast_srt.
resource "unifi_port_forward" "broadcast_srt_cameras" {
  name     = "qoax-broadcast SRT cameras"
  protocol = "udp"

  wan = {
    port = "8891-8896"
  }

  forward = {
    ip   = "192.168.12.23"
    port = "8891-8896"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): as broadcast_srt, the UI saved this rule with pfwd_interface
  #   "all", which wan.interface cannot declare.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}

# Tally for Unity Intercom Server on mac4o-mini (docs/unity-intercom.md). The
# server listens for TSL 3.1 on TCP 20110, its Tally Port, and shows each
# camera's tally on the client of the operator who has that Tally ID. A
# converter at the venue reads the video mixer and connects out to
# intercom.qo.ax:20110, so the venue needs no forward of its own. TSL 3.1 has
# no authentication: anyone who reaches the port can light a client's tally.
# No source limit all the same, because venue addresses are not known in
# advance, as for broadcast_srt.
resource "unifi_port_forward" "unity_intercom_tally" {
  name     = "Unity Intercom TSL tally"
  protocol = "tcp"

  wan = {
    port = "20110"
  }

  forward = {
    ip   = unifi_client.mac4o_mini.fixed_ip
    port = "20110"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): as broadcast_srt, the UI saved this rule with pfwd_interface
  #   "all", which wan.interface cannot declare.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}

# The ingress VM, which sends 80 and 443 to each tenant by name
# (docs/ingress.md). TCP, which is all HAProxy routes. On all WANs, so that a
# tenant whose records follow the active line keeps working after a failover.
# No source limit: tenants that are not behind Cloudflare take visitors from
# any address.
resource "unifi_port_forward" "ingress" {
  name     = "ingress"
  protocol = "tcp"

  wan = {
    port = "80,443"
  }

  forward = {
    ip   = unifi_client.ingress.fixed_ip
    port = "80,443"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): as broadcast_srt, the controller stores this rule with
  #   pfwd_interface "all", which wan.interface cannot declare.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}

# Qoax's WireGuard VM for its members (clients.tf), public as vpn.qo.ax. UDP
# 443, because school and venue networks often block unusual ports but let
# QUIC through. So the ingress cannot take HTTP/3 on UDP 443 while this
# forward exists. No source limit, because members connect from addresses
# that nobody knows in advance. On all WANs, so that members can connect again
# after a failover, when the record follows the active line.
resource "unifi_port_forward" "qoax_member_vpn" {
  name     = "qoax-member-vpn WireGuard"
  protocol = "udp"

  wan = {
    port = "443"
  }

  forward = {
    ip   = unifi_client.qoax_member_vpn.fixed_ip
    port = "443"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): as broadcast_srt, the controller stores this rule with
  #   pfwd_interface "all", which wan.interface cannot declare.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}

# The owner's Minecraft server (docs/minecraft.md), public as mc.penchev.dev.
# TCP alone, because the server has query off. No source limit, because
# players connect from addresses that nobody knows in advance. The host limits
# the connections of each address, and the server admits only the players on
# its allow list. On all WANs, so that players can connect again after a
# failover, when the record follows the active line.
resource "unifi_port_forward" "minecraft" {
  name     = "Minecraft"
  protocol = "tcp"

  wan = {
    port = "25565"
  }

  forward = {
    ip   = unifi_client.minecraft.fixed_ip
    port = "25565"
  }

  destination_ips = [
    { destination_ip = "any", interface = "wan" },
    { destination_ip = "any", interface = "wan2" },
  ]

  # FIXME(unifi): as broadcast_srt, the controller stores this rule with
  #   pfwd_interface "all", which wan.interface cannot declare.
  lifecycle {
    ignore_changes = [wan.interface]
  }
}
