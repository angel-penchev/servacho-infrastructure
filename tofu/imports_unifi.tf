# The WireGuard VM's reservation was set on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by MAC. The block is
# inert once applied; remove it in a later change.
import {
  id = "bc:24:11:a7:ee:99"
  to = module.unifi.unifi_client.qoax_member_vpn
}

# The WireGuard VM's forward was made on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by its _id. The block
# is inert once applied; remove it in a later change.
import {
  id = "6706ece8-ca5c-4c6b-9a03-b7c4d8147ea1"
  to = module.unifi.unifi_port_forward.qoax_member_vpn
}
