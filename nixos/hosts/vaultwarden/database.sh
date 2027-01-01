# shellcheck shell=bash
# Runs before each start of Vaultwarden, as its user.
#
# A new version can change the database for good. An older version then still
# starts, but the clients can no longer synchronise. So before the first start
# of another version, this keeps a copy of the database under the name of the
# version that last used it. If an older version comes back, it gets its copy.
set -euo pipefail
: "${DATA_DIR:?}" "${COPIES_DIR:?}" "${PROGRAM:?}"

db=$DATA_DIR/db.sqlite3
version=$(basename "$(dirname "$(dirname "$PROGRAM")")")
last=
[[ ! -e $COPIES_DIR/last ]] || last=$(<"$COPIES_DIR/last")

refuse() {
  echo "$* Vaultwarden does not start. See docs/vaultwarden.md, \"Updates\"." >&2
  exit 1
}

# The names of the migrations that a version has are in its program.
knows_database() {
  local newest
  newest=$(sqlite3 "$1" 'SELECT max(version) FROM __diesel_schema_migrations')
  [[ $newest =~ ^[0-9]{14}$ ]] || refuse "$1 is not a Vaultwarden database."
  grep -qaF "${newest:0:4}-${newest:4:2}-${newest:6:2}-${newest:8}" "$PROGRAM"
}

if [[ ! -s $db ]]; then
  # Without this, Vaultwarden makes an empty vault that looks healthy.
  [[ -z $last ]] || refuse "$db is gone."
  echo "$version" >"$COPIES_DIR/last"
  exit 0
fi

if [[ $last != "$version" ]]; then
  copy=$COPIES_DIR/${last:-unknown}.sqlite3
  rm -f "$copy.new"
  sqlite3 "$db" ".timeout 10000" ".backup '$copy.new'"
  [[ -s $copy.new && $(sqlite3 "$copy.new" 'PRAGMA quick_check') == ok ]] || refuse "The copy of $db is not good."
  mv "$copy.new" "$copy"
  echo "Kept the database of ${last:-an unknown version} in $copy."
fi

if ! knows_database "$db"; then
  own=$COPIES_DIR/$version.sqlite3
  [[ $last != "$version" && -s $own ]] || refuse "A newer version changed $db, and $version has no copy."
  # An older copy can miss many changes, so a person must decide.
  [[ -n $(find "$own" -mmin -1440) ]] || refuse "A newer version changed $db, and the copy of $version is older than a day."
  knows_database "$own" || refuse "$own is from a newer version too."
  cp "$own" "$db.new"
  # The copy above holds all changes, so the log of the old file can go.
  rm -f "$db-wal" "$db-shm"
  mv "$db.new" "$db"
  echo "$version is back with its own database. Changes since the update are only in $copy."
fi

echo "$version" >"$COPIES_DIR/last"
find "$COPIES_DIR" -name '*.sqlite3' -mtime +30 -delete
