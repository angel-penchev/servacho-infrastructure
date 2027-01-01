# shellcheck shell=bash
# Sourced on the host by deploy.sh, which calls the two functions.

# Visitors are connected at every hour, so waiting for none would stop the
# updates. docs/nixos-updates.md says how to hold them during an event.
busy() {
  return 1
}

# After a reload that failed, the old HAProxy goes on and only the unit's status
# text shows it. Port 80 answers a name that no tenant has with a 404. One
# tenant that HAProxy reaches proves the way to the servers. A tenant that is
# down is not a fault of this host. HAProxy counts a server as up for less than
# 10 seconds after a start, which is why deploy.sh asks twice.
healthy() {
  [[ $(systemctl show -P StatusText haproxy.service) == Ready. ]] &&
    [[ $(curl -s --max-time 5 -o /dev/null -w '%{http_code}' http://127.0.0.1/) == 404 ]] &&
    curl -sS --fail --max-time 5 http://127.0.0.1:8405/metrics | awk '
      $0 == "haproxy_frontend_status{proxy=\"https\",state=\"UP\"} 1" { https = 1 }
      /^haproxy_backend_status\{proxy="https-.*state="UP"\} 1$/ { tenant = 1 }
      END { exit !(https && tenant) }'
}
