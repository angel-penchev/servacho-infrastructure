# The minecraft VM's reservation was set on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by MAC. The block is
# inert once applied. Remove it in a later change.
import {
  id = "bc:24:11:f8:a5:62"
  to = module.unifi.unifi_client.minecraft
}

# The minecraft VM's forward was made on the controller first
# (docs/unifi-browser-changes.md) and is adopted here by its _id. The block
# is inert once applied. Remove it in a later change.
import {
  id = "aee58ecf-013a-49a9-b0e0-c33ebf204dbc"
  to = module.unifi.unifi_port_forward.minecraft
}
