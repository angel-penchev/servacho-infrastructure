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
# /alive reads the database. A certificate is valid for 90 days, and a new one
# comes after 60. The unit that orders it does not fail if a first order fails
# (configuration.nix), so an old file is the only sign.
healthy() {
  curl -sS --fail --max-time 10 --haproxy-protocol -o /dev/null \
    --resolve bitwarden.penchev.dev:443:127.0.0.1 https://bitwarden.penchev.dev/alive &&
    [[ -n $(find /var/lib/acme/bitwarden.penchev.dev/fullchain.pem -mtime -75) ]]
}
