# shellcheck shell=bash
# Sourced on the host by deploy.sh, which calls the two functions.

# The clients keep a copy of the vault, so a restart disturbs nobody. A restart
# in a backup makes that backup fail.
busy() {
  local unit
  for unit in backup-vaultwarden restic-backups-vaultwarden acme-order-renew-bitwarden.penchev.dev; do
    [[ $(systemctl show -P ActiveState "$unit.service") =~ ^(inactive|failed)$ ]] || return 0
  done
  return 1
}

# Goes through nginx with the public name, so it also checks the certificate.
# /alive only connects to the database. database.sh makes sure that Vaultwarden
# does not start with a database that it does not know. Let's Encrypt renews
# with 15 days or more left, so 10 days mean that the renewal does not work.
healthy() {
  local certificate end
  certificate=$(curl -sS --fail --max-time 10 --haproxy-protocol -o /dev/null -w '%{certs}' \
    --resolve bitwarden.penchev.dev:443:127.0.0.1 https://bitwarden.penchev.dev/alive) || return 1
  end=$(sed -n '/^Expire date: */{s///p;q;}' <<<"$certificate")
  [[ -n $end ]] && (($(date -d "$end" +%s) > $(date +%s) + 10 * 86400))
}
