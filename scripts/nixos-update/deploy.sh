#!/usr/bin/env bash
# Deploys a checked nixpkgs update from the root plane, in the order of
# hosts.json, one host at a time:
#   deploy.sh prepare   checks the hosts and the plan, and makes the snapshots
#   deploy.sh roll      updates each host, and stops at the first that fails
# HOSTS is the list from select_update.py: hosts.json with the store paths of the
# system before and after the update. DEADLINE is the end of the night, as a
# Unix timestamp. The checkout is the merge (merge.sh).
set -euo pipefail
: "${HOSTS:?}" "${RUNNER_TEMP:?}" "${DEADLINE:?}"

here=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=scripts/lib/tenant-plane.sh
source "$here/../lib/tenant-plane.sh"
pve_token=$("$BAO" kv get -mount=secret -field=api_token proxmox)
(
  umask 077
  printf 'Authorization: PVEAPIToken=%s\n' "$pve_token" >"$work/pve"
)
snapshot_prefix=nixos_update_

say() {
  echo "$*"
  echo "$*" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
}

# Sets name, address, module, node, vm_id and after from one entry of HOSTS.
use_host() {
  local host=$1
  name=$(jq -r .name <<<"$host")
  address=$(jq -r .address <<<"$host")
  module=$(jq -r .module <<<"$host")
  node=$(jq -r .node <<<"$host")
  vm_id=$(jq -r .vm_id <<<"$host")
  after=$(jq -r .after <<<"$host")
}

# Runs the script on stdin as root on the host, with the host's functions.
on_host() {
  cat "$here/hosts/$name.sh" - | ssh -i "$work/key" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o LogLevel=ERROR \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$here/known_hosts" \
    "root@$address" bash -s -- "$@"
}

current_system() {
  on_host <<<'readlink /run/current-system'
}

# Succeeds when the host runs the given system and is healthy, twice in a row.
# A service that restarts again and again can look healthy once.
wait_healthy() {
  local expected=$1 passes=0 try
  for ((try = 0; try < 36; try++)); do
    if on_host "$expected" <<'PROBE'; then
[[ $(readlink /run/current-system) == "$1" ]] && [[ $(systemctl is-system-running) == running ]] && healthy
PROBE
      passes=$((passes + 1))
      [[ $passes -lt 2 ]] || return 0
    else
      passes=0
    fi
    sleep 10
  done
  on_host <<<'systemctl --failed --no-legend --plain | cut -d" " -f1' || true
  return 1
}

reboot_host() {
  local before now try
  before=$(on_host <<<'cat /proc/sys/kernel/random/boot_id') || return 1
  # The connection can end before the command returns.
  on_host <<<'systemctl reboot' || true
  for ((try = 0; try < 60; try++)); do
    sleep 5
    now=$(on_host <<<'cat /proc/sys/kernel/random/boot_id' 2>/dev/null) || continue
    [[ $now == "$before" ]] || return 0
  done
  return 1
}

# A switch does not replace the running kernel, nor systemd in the initrd. Only
# a clear answer prevents the restart, so a lost connection causes one.
needs_reboot() {
  local answer
  answer=$(
    on_host <<'PROBE' || true
for part in kernel initrd kernel-modules; do
  [[ $(readlink -f "/run/booted-system/$part") == $(readlink -f "/run/current-system/$part") ]] || exit 0
done
echo same
PROBE
  )
  [[ $answer != same ]]
}

# Succeeds only when the host itself says that nothing uses it.
idle() {
  [[ $(on_host <<<'if busy; then echo busy; else echo idle; fi') == idle ]]
}

# Ends the run without an error if a deploy would disturb someone now.
stop_if_unwanted() {
  local host
  for host in "${list[@]}"; do
    use_host "$host"
    idle || {
      say "$name is in use or did not answer, so nothing was updated. A later run tries again."
      exit 0
    }
  done
  if (($(date +%s) >= DEADLINE)); then
    say "The night is over, so nothing was updated. A later run tries again."
    exit 0
  fi
}

pve() {
  curl -sS --fail-with-body --cacert "$here/proxmox-ca.pem" --connect-timeout 10 --max-time 60 \
    -H "@$work/pve" -X "$1" "https://192.168.5.10:8006/api2/json/nodes/$node/$2" "${@:3}"
}

pve_task() {
  local answer task status try
  answer=$(pve "$@") || {
    echo "::error::Proxmox refused the request: $answer"
    return 1
  }
  task=$(jq -er '.data | strings | @uri' <<<"$answer") || return 1
  for ((try = 0; try < 60; try++)); do
    status=$(pve GET "tasks/$task/status") || return 1
    if [[ $(jq -r .data.status <<<"$status") == stopped ]]; then
      status=$(jq -r .data.exitstatus <<<"$status")
      [[ $status == OK ]] || echo "::error::The Proxmox task ended with: $status"
      [[ $status == OK ]]
      return
    fi
    sleep 2
  done
  echo "::error::The Proxmox task did not end."
  return 1
}

# Makes the new snapshot first, then removes those of earlier updates.
snapshot() {
  local new old
  new=$snapshot_prefix$(date -u +%Y%m%d%H%M%S)
  # No vmstate: the VM's memory holds secrets.
  pve_task POST "qemu/$vm_id/snapshot" --data-urlencode "snapname=$new" || return 1
  old=$(pve GET "qemu/$vm_id/snapshot" | jq -r --arg prefix "$snapshot_prefix" --arg new "$new" \
    '.data[].name | select(startswith($prefix) and . != $new)') || return 1
  for old in $old; do
    pve_task DELETE "qemu/$vm_id/snapshot/$old" || return 1
  done
}

# Plans the given hosts only, and fails if the plan would do more than switch
# them to the checked systems.
checked_plan() {
  local hosts=$1 plan=$2 targets
  mapfile -t targets < <(jq -r '.[] | "-target=\(.module).module.deploy"' <<<"$hosts")
  tofu -chdir=tofu plan -no-color -input=false -parallelism=2 "${targets[@]}" -out="$plan" || return 1
  if ! tofu -chdir=tofu show -json "$plan" |
    jq -e --argjson hosts "$hosts" -f "$here/plan.jq" >/dev/null; then
    echo "::error::The plan above does not only switch the checked hosts to the checked systems."
    return 1
  fi
}

roll_back() {
  local old=$1 tainted answer=0
  echo "::error::The update failed on $name."
  on_host "$old" <<'RESTORE' || answer=$?
set -e
# After the time limit of the apply, its switch still runs here and holds this
# lock. The new switch would fail. Only the apply starts a switch through this
# path. A person's "nixos-rebuild switch" uses the store path.
pkill -f '^/nix/var/nix/profiles/system/bin/switch-to-configuration switch$' || true
mkdir -p /run/nixos
flock -w 60 /run/nixos/switch-to-configuration.lock true
# A host with this function can have data that its previous system cannot read.
# Then the failed system is the better one, until a person looks.
if declare -F can_return >/dev/null && ! can_return "$1"; then exit 3; fi
nix-env -p /nix/var/nix/profiles/system --set "$1"
"$1/bin/switch-to-configuration" boot
RESTORE
  if [[ $answer == 3 ]]; then
    say "$name failed. Its previous system cannot read its data now, so the new system stays. It needs a person now."
  elif [[ $answer == 0 ]] && reboot_host && wait_healthy "$old"; then
    say "$name failed and runs its previous system again."
  else
    say "$name failed and did NOT come back with its previous system. It needs a person now."
  fi
  # A failed switch taints its resource, and the next apply would deploy the
  # failed system again.
  tainted=$(tofu -chdir=tofu show -json |
    jq --arg address "$module.module.deploy.null_resource.nixos-rebuild" \
      'any(.. | objects; .address? == $address and .tainted? == true)') || tainted=unknown
  if [[ $tainted != false ]] &&
    ! tofu -chdir=tofu untaint "$module.module.deploy.null_resource.nixos-rebuild"; then
    say "The next OpenTofu apply can deploy the failed system to $name again. Untaint its nixos-rebuild first."
  fi
  exit 1
}

roll_host() {
  local host=$1 old try plan=$RUNNER_TEMP/host.plan
  use_host "$host"
  old=$(current_system)
  # Someone can have come after the merge. The host gets the update in the end,
  # because main already has it.
  for ((try = 0; try < 30; try++)); do
    ! idle || break
    sleep 60
  done
  checked_plan "[$host]" "$plan"
  # The switch runs over SSH without a time limit of its own.
  timeout -k 2m 30m tofu -chdir=tofu apply -no-color -input=false -parallelism=2 "$plan" || roll_back "$old"
  wait_healthy "$after" || roll_back "$old"
  if needs_reboot; then
    reboot_host || roll_back "$old"
    wait_healthy "$after" || roll_back "$old"
    say "$name is updated and restarted."
  else
    say "$name is updated. It needed no restart."
  fi
}

mapfile -t list < <(jq -c '.[]' <<<"$HOSTS")
case ${1:-} in
  prepare)
    for host in "${list[@]}"; do
      use_host "$host"
      old=$(current_system)
      wait_healthy "$old" || {
        echo "::error::$name is not healthy, so nothing was updated."
        exit 1
      }
    done
    stop_if_unwanted
    tofu -chdir=tofu init -input=false
    checked_plan "$HOSTS" "$RUNNER_TEMP/all.plan"
    for host in "${list[@]}"; do
      use_host "$host"
      snapshot || {
        echo "::error::$name has no new snapshot, so nothing was updated."
        exit 1
      }
    done
    # Again, because the steps before it can take many minutes.
    stop_if_unwanted
    echo "ready=true" >>"$GITHUB_OUTPUT"
    ;;
  roll)
    for host in "${list[@]}"; do
      roll_host "$host"
    done
    ;;
  *)
    echo "Use prepare or roll" >&2
    exit 2
    ;;
esac
