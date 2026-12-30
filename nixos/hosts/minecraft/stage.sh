# Copies the live world to a staging directory that restic can read at any
# speed. The unit's ExecStopPost turns saving on again, whatever happens here.
#
# "Saved the game" is not the end of the writes. The server can still have
# point-of-interest files in flight, and after save-off it still saves the
# entities of each chunk that unloads and each player who leaves. Thus the
# script copies until one pass finds no change. That pass proves that no file
# was written while an earlier pass read it.

world=$DATA_DIR/world

# rsync compares times in whole seconds by default. A region file keeps its
# size when a chunk in it changes, so a write in the same second would stay
# out of the copy. --modify-window=-1 compares nanoseconds.
copy() {
  rsync -a --delete --modify-window=-1 --itemize-changes --exclude=/session.lock \
    "$world/" "$STAGING_DIR/world/"
}

# The invocation ID changes with each start, so it also shows a restart.
server() {
  systemctl show -p ActiveState -p InvocationID minecraft.service
}

fail() {
  echo "$1" >&2
  exit 1
}

# A last look at the server, because a stop or a start writes to the world. A
# link in the world would be in the snapshot without the files behind it.
finish() {
  local links
  links=$(find "$STAGING_DIR/world" -type l -print -quit)
  [ -z "$links" ] || fail "the world contains a link: $links"
  [ "$(server)" = "$before" ] || fail "the server started or stopped during the copy"
  exit 0
}

cursor() {
  journalctl -n 0 --show-cursor | sed -n 's/^-- cursor: //p'
}

# answer <cursor> <pattern>: the time of the first system message that matches,
# or nothing. A player's text does not have this prefix. journalctl --grep is
# not in use, because it fails in the same way for no match and for an error.
answer() {
  local lines
  lines=$(journalctl -q -o short-unix -u minecraft.service "--after-cursor=$1") || return
  sed -nE "/^[0-9.]+ [^ ]+ [^ ]+: \[[0-9:]{8}\] \[Server thread\/INFO\]: System chat: ($2)\$/{s/ .*//p;q}" <<<"$lines"
}

# All players and chunks are saved in one tick, so they agree with each other.
flush() {
  local tries=120
  flushed=$(cursor)
  minecraft-console save-all flush
  until saved_at=$(answer "$flushed" 'Saved the game') && [ -n "$saved_at" ]; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || fail "the server did not save the world in 120 seconds"
    sleep 1
  done
  sleep 5
}

# A second start of the backup joins the restic that runs, but it starts this
# script again. The staging directory must not change while restic reads it.
# The weekly check locks the repository.
for unit in restic-backups-minecraft minecraft-backup-check; do
  state=$(systemctl show -P ActiveState "$unit.service")
  case $state in
    inactive | failed) ;;
    *) fail "$unit is still running. Start again when it ends" ;;
  esac
done

# With no world here, --delete would empty the last good copy.
if [ ! -s "$world/level.dat" ] || [ ! -d "$world/dimensions/minecraft/overworld/region" ]; then
  fail "no complete world in $world"
fi

mkdir -p "$STAGING_DIR/world"
for list in whitelist ops banned-players banned-ips; do
  if [ ! -f "$DATA_DIR/$list.json" ] || [ -L "$DATA_DIR/$list.json" ]; then
    fail "$list.json is missing or is a link"
  fi
  cp "$DATA_DIR/$list.json" "$STAGING_DIR/$list.json"
  jq -se 'length == 1 and (.[0] | type == "array" and all(.[]; type == "object"))' \
    "$STAGING_DIR/$list.json" >/dev/null || fail "$list.json is damaged"
done

before=$(server)
case $before in
  *ActiveState=inactive* | *ActiveState=failed*)
    copy >/dev/null
    finish
    ;;
  *ActiveState=active*) ;;
  *) fail "the server is starting or stopping" ;;
esac

# Most of the copy happens while saving is still on, so that it is off for a
# short time only. rsync exits with 24 when a file goes away during the copy.
copy >/dev/null || [ $? -eq 24 ]

# The server refuses commands until its start is complete.
mark=$(cursor)
deadline=$((SECONDS + 300))
until [ -n "$(answer "$mark" 'Automatic saving is now disabled|Saving is already turned off')" ]; do
  [ "$SECONDS" -lt "$deadline" ] || fail "the server did not answer in 300 seconds"
  minecraft-console save-off
  sleep 2
done
flush

# No pause between the passes: while a player explores, there is a new change
# every second, and only a short pass fits between two of them.
deadline=$((SECONDS + 300))
while [ "$SECONDS" -lt "$deadline" ]; do
  status=0
  changes=$(copy) || status=$?
  case $status in
    0) ;;
    24) continue ;;
    *) exit "$status" ;;
  esac
  [ -z "$changes" ] || continue

  # The server saves a player who leaves, but not the chests that the player
  # used after the flush. Such a copy would lose or double the items. The time
  # in the journal is some milliseconds late, so the log line counts too.
  players=$(find "$STAGING_DIR/world/players/data" -name '*.dat' -newermt "@$saved_at")
  left=$(answer "$flushed" '.* left the game')
  if [ -n "$players" ] || [ -n "$left" ]; then
    flush
    continue
  fi
  # A line about a player is newer than the flush, so while the journal still
  # has the flush, it has that line too. A later save does not prove that.
  seen=$(answer "$flushed" 'Saved the game')
  [ "$seen" = "$saved_at" ] || fail "the journal lost lines during the copy"
  finish
done

fail "each copy in 300 seconds found a change"
