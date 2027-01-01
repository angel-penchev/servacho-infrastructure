# shellcheck shell=bash
# Runs before each start of Vaultwarden, as its user. With "check", it only
# answers if PROGRAM knows the database (scripts/nixos-update/hosts/vaultwarden.sh).
#
# A new version can change the database for good. An older version then still
# starts, but the clients can no longer synchronise. So this refuses to start a
# version that does not know the database. Before the first start of another
# version, it keeps a copy.
set -euo pipefail
: "${DATA_DIR:?}" "${COPIES_DIR:?}" "${PROGRAM:?}"
export LC_ALL=C

db=$DATA_DIR/db.sqlite3

refuse() {
  echo "$* Vaultwarden does not start. See docs/vaultwarden.md, \"Updates\"." >&2
  exit 1
}

# The names of the migrations that a version has are in its program, for
# example 2026-12-08-120000_add_organization_key_id. The database has the part
# before "_", without the dashes. Upstream also adds migrations with older
# dates, so the newest one alone proves nothing.
knows_database() {
  local known applied migration
  known=$(grep -aoE '[0-9][0-9-]{7,}_' "$PROGRAM" | tr -d '_-')
  applied=$(sqlite3 -readonly "$db" '.timeout 10000' 'SELECT version FROM __diesel_schema_migrations') ||
    refuse "$db cannot be read."
  [[ -n $applied ]] || refuse "$db is not a Vaultwarden database."
  for migration in $applied; do
    [[ "$known"$'\n' == *"$migration"$'\n'* ]] || return 1
  done
}

is_good() {
  [[ -s $1 && $(sqlite3 "${@:2}" "$1" '.timeout 10000' 'PRAGMA quick_check') == ok ]] &&
    sqlite3 "${@:2}" "$1" '.timeout 10000' 'SELECT count(*) FROM ciphers' >/dev/null
}

if [[ ${1:-} == check ]]; then
  is_good "$db" -readonly && knows_database
  exit
fi

if [[ ! -s $db ]]; then
  # Without this, Vaultwarden makes an empty vault that looks healthy.
  [[ -z $(find "$COPIES_DIR" -mindepth 1 -print -quit) ]] || refuse "$db is gone."
  exit 0
fi
is_good "$db" -readonly || refuse "$db is damaged."
knows_database || refuse "A newer version changed $db, and $PROGRAM cannot use it."

version=$(basename "$(dirname "$(dirname "$PROGRAM")")")
last=
[[ ! -e $COPIES_DIR/last ]] || last=$(<"$COPIES_DIR/last")
if [[ $last != "$version" ]]; then
  copy=$COPIES_DIR/$(date -u +%Y%m%dT%H%M%S%N).${last:-unknown}.sqlite3
  sqlite3 "$db" ".timeout 10000" ".backup '$copy.new'"
  is_good "$copy.new" || refuse "The copy of $db is not good."
  mv "$copy.new" "$copy"
  echo "Kept a copy of the database in $copy."
  echo "$version" >"$COPIES_DIR/last.new"
  mv "$COPIES_DIR/last.new" "$COPIES_DIR/last"
fi
find "$COPIES_DIR" -name '*.sqlite3*' -mtime +30 -delete
