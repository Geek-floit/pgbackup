#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$PROJECT_DIR/config/config.env}"
# shellcheck disable=SC1090
source "$CONFIG_FILE"

log() { printf '%s [backup] %s\n' "$(date -Is)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

mkdir -p "$BACKUP_DIR"
chmod 750 "$BACKUP_DIR" 2>/dev/null || true

command -v docker >/dev/null || die "docker is not installed"
docker inspect -f '{{.State.Running}}' "$DB_CONTAINER" 2>/dev/null | grep -qx 'true' \
  || die "container $DB_CONTAINER is not running"

TS="$(date -u +%Y%m%dT%H%M%S)"
BASE="appdb_${TS}_$$"
DUMP="$BACKUP_DIR/${BASE}.dump"
META="$BACKUP_DIR/${BASE}.meta"
SHA="$BACKUP_DIR/${BASE}.sha256"

TMP="$(mktemp "${DUMP}.tmp.XXXXXX")"
cleanup() { rm -f "$TMP"; }
trap cleanup EXIT

log "pg_dump: $DB_NAME -> $DUMP"

if ! docker exec -e PGPASSWORD="$DB_PASSWORD" -T "$DB_CONTAINER" \
  pg_dump -h 127.0.0.1 -U "$DB_USER" -d "$DB_NAME" \
  -Fc --no-owner --no-privileges > "$TMP"; then
  die "pg_dump failed"
fi

[ -s "$TMP" ] || die "dump file is empty"

if ! docker exec -i "$DB_CONTAINER" pg_restore --list < "$TMP" >/dev/null 2>&1; then
  die "archive validation failed: pg_restore --list"
fi

query() {
  docker exec -e PGPASSWORD="$DB_PASSWORD" -T "$DB_CONTAINER" \
    psql -h 127.0.0.1 -U "$DB_USER" -d "$DB_NAME" \
    -v ON_ERROR_STOP=1 -tAc "$1"
}

ROW_COUNT="$(query "SELECT count(*) FROM ${VERIFY_TABLE};")" \
  || die "cannot read row count from ${VERIFY_TABLE}"

DATA_HASH="$(query "SELECT md5(coalesce(string_agg(md5(id::text || ':' || payload), '' ORDER BY id), '')) FROM ${VERIFY_TABLE};")" \
  || die "cannot compute data hash"

mv "$TMP" "$DUMP"
trap - EXIT

(
  cd "$BACKUP_DIR"
  sha256sum "$(basename "$DUMP")" > "$(basename "$SHA")"
)

SHA256="$(cut -d' ' -f1 "$SHA")"

cat > "$META" <<METAEOF
backup_file=$(basename "$DUMP")
created_at=$(date -u +%FT%TZ)
db_name=$DB_NAME
row_count=$ROW_COUNT
data_hash=$DATA_HASH
sha256=$SHA256
METAEOF

chmod 640 "$DUMP" "$SHA" "$META"

log "backup ready: rows=$ROW_COUNT sha256=$SHA256"

KEEP="${RETENTION_MIN:-3}"
mapfile -t DUMPS < <(
  find "$BACKUP_DIR" -maxdepth 1 -type f -name 'appdb_*.dump' \
    -printf '%T@ %p\n' | sort -nr | cut -d' ' -f2-
)

if (( ${#DUMPS[@]} > KEEP )); then
  for OLD in "${DUMPS[@]:KEEP}"; do
    if [ "$(find "$OLD" -maxdepth 0 -mtime +"${RETENTION_DAYS:-7}" -print -quit)" = "$OLD" ]; then
      log "retention: remove $OLD"
      rm -f "$OLD" "${OLD%.dump}.sha256" "${OLD%.dump}.meta"
    fi
  done
fi
