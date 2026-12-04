# The ingress VM's reservation was set on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by MAC. The block is
# inert once applied; remove it in a later change.
import {
  id = "bc:24:11:d4:25:0c"
  to = module.unifi.unifi_client.ingress
}

# The ingress forward was made on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by its _id. The block
# is inert once applied; remove it in a later change.
import {
  id = "99999680-9b6c-4c07-a68b-2bd5c3f4fca1"
  to = module.unifi.unifi_port_forward.ingress
}

# The vaultwarden VM's reservation was set on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by MAC. The block is
# inert once applied; remove it in a later change.
import {
  id = "bc:24:11:d4:96:e8"
  to = module.unifi.unifi_client.vaultwarden
}
