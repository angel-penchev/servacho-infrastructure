#!/usr/bin/env bash
set -euo pipefail

expected=$(nix eval --raw "path:$PWD/nixos#nixosConfigurations.servacho-management-plane.config.services.github-runners.management-runner.package.outPath")
listener="$expected/lib/github-runner/Runner.Listener"

# The runner uses a dynamic account. Its own process can read the listener's
# executable, even when /proc hides processes of other users.
probe=$(cat <<'PROBE'
set -eu
unit=github-runner-management-runner.service
systemctl=/run/current-system/sw/bin/systemctl
"$systemctl" is-active --quiet "$unit"
pid=$("$systemctl" show "$unit" -p MainPID --value)
test "$pid" -gt 1
test -f /var/lib/github-runner/management-runner/.runner
readlink -f "/proc/$pid/exe"
PROBE
)
[[ $(bash -c "$probe") == "$listener" ]] || {
  echo "::error::The Servacho listener does not match the pin."
  exit 1
}
echo "Servacho runs $listener"

# The deployment key stays on the root plane. No token goes to the tenants.
BAO="$(nix build --no-link --print-out-paths ./nixos#openbao)/bin/bao"
# shellcheck source=scripts/lib/tenant-plane.sh
source scripts/lib/tenant-plane.sh
failed=0
for host in 192.168.10.15 192.168.13.15; do
  # Each ephemeral runner takes 30 seconds to register after a job.
  matched=false
  for attempt in 1 2 3; do
    if actual=$(ssh -i "$work/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 \
      -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PWD/scripts/runner-update/known_hosts" \
      "root@$host" 'bash -s' <<<"$probe") && [[ "$actual" == "$listener" ]]; then
      matched=true
      break
    fi
    if (( attempt < 3 )); then sleep 40; fi
  done
  if [[ "$matched" == true ]]; then
    echo "$host runs $listener"
  else
    echo "::error::Cannot verify the pinned listener on $host."
    failed=1
  fi
done
exit "$failed"
