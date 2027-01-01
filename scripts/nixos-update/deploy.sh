#!/usr/bin/env bash
# Deploys a checked nixpkgs update from the root plane, in the order of
# hosts.json, one host at a time:
#   deploy.sh prepare   checks the hosts and the plan, and changes nothing
#   deploy.sh roll      updates each host, and stops at the first that fails
# HOSTS is the list from select_update.py: hosts.json with the store paths of the
# system before and after the update. The checkout is the merge (merge.sh).
set -euo pipefail
: "${HOSTS:?}" "${RUNNER_TEMP:?}"

here=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=scripts/lib/tenant-plane.sh
source "$here/../lib/tenant-plane.sh"
(
  umask 077
  printf 'Authorization: PVEAPIToken=%s\n' "$("$BAO" kv get -mount=secret -field=api_token proxmox)" >"$work/pve"
)
pve_node=https://192.168.5.10:8006/api2/json/nodes/Servacho-Gosho
snapshot_name=nixos_update

say() {
  echo "$*"
  echo "$*" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
}

# Sets name, address, module, vm_id and after from one entry of HOSTS.
use_host() {
  local host=$1
  name=$(jq -r .name <<<"$host")
  address=$(jq -r .address <<<"$host")
  module=$(jq -r .module <<<"$host")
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

# A switch does not replace the running kernel, nor systemd in the initrd.
needs_reboot() {
  [[ $(on_host <<'PROBE') == reboot ]]
for part in kernel initrd kernel-modules; do
  if [[ $(readlink -f "/run/booted-system/$part") != $(readlink -f "/run/current-system/$part") ]]; then
    echo reboot
    exit
  fi
done
PROBE
}

pve() {
  curl -fsSk -H "@$work/pve" -X "$1" "$pve_node/$2" "${@:3}"
}

pve_task() {
  local task status try
  task=$(pve "$@" | jq -er '.data | strings | @uri') || return 1
  for ((try = 0; try < 60; try++)); do
    status=$(pve GET "tasks/$task/status") || return 1
    if [[ $(jq -r .data.status <<<"$status") == stopped ]]; then
      [[ $(jq -r .data.exitstatus <<<"$status") == OK ]]
      return
    fi
    sleep 2
  done
  return 1
}

# Keeps one snapshot, from before the last update.
snapshot() {
  local list
  list=$(pve GET "qemu/$vm_id/snapshot") || return 1
  if jq -e --arg name "$snapshot_name" 'any(.data[]; .name == $name)' <<<"$list" >/dev/null; then
    pve_task DELETE "qemu/$vm_id/snapshot/$snapshot_name" || return 1
  fi
  # No vmstate: the VM's memory holds secrets.
  pve_task POST "qemu/$vm_id/snapshot" --data-urlencode "snapname=$snapshot_name"
}

# Plans the given hosts only, and fails if the plan would do more than switch
# them to the checked systems.
checked_plan() {
  local hosts=$1 plan=$2 targets
  mapfile -t targets < <(jq -r '.[] | "-target=\(.module).module.deploy"' <<<"$hosts")
  tofu -chdir=tofu plan -no-color -input=false -parallelism=2 "${targets[@]}" -out="$plan" || return 1
  if ! tofu -chdir=tofu show -json "$plan" |
    jq -e --argjson hosts "$hosts" -f "$here/plan.jq" >/dev/null; then
    echo "::error::The plan changes more than the systems of the checked hosts."
    return 1
  fi
}

roll_back() {
  local old=$1
  echo "::error::The update failed on $name."
  # A tainted resource would make the next apply deploy the failed system again.
  tofu -chdir=tofu untaint "$module.module.deploy.null_resource.nixos-rebuild" >/dev/null 2>&1 || true
  if on_host "$old" <<'RESTORE' && reboot_host && wait_healthy "$old"; then
set -e
nix-env -p /nix/var/nix/profiles/system --set "$1"
"$1/bin/switch-to-configuration" boot
RESTORE
    say "$name failed and runs its previous system again."
  else
    say "$name failed and did NOT come back with its previous system. It needs a person now."
  fi
  exit 1
}

roll_host() {
  local host=$1 old plan=$RUNNER_TEMP/host.plan
  use_host "$host"
  old=$(current_system)
  snapshot || {
    echo "::error::No snapshot of $name, so it was not updated."
    exit 1
  }
  checked_plan "[$host]" "$plan"
  tofu -chdir=tofu apply -no-color -input=false -parallelism=2 "$plan" || roll_back "$old"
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
      wait_healthy "$(current_system)" || {
        echo "::error::$name is not healthy, so nothing was updated."
        exit 1
      }
      if on_host <<<busy; then
        say "$name is in use, so nothing was updated. A later run tries again."
        exit 0
      fi
    done
    tofu -chdir=tofu init -input=false
    checked_plan "$HOSTS" "$RUNNER_TEMP/all.plan"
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
