#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="${CONFIG_FILE:-$PROJECT_DIR/config/config.env}"
# shellcheck disable=SC1090
source "$CONFIG_FILE"

log() { printf '%s [restore] %s\n' "$(date -Is)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <backup-file.dump> [target-db]" >&2
  exit 2
fi

BACKUP_FILE="$(realpath "$1")"
TARGET_DB="${2:-$DB_NAME}"
BACKUP_DIR="$(dirname "$BACKUP_FILE")"
BASENAME="$(basename "$BACKUP_FILE")"
SHA_FILE="${BACKUP_FILE}.sha256"
META_FILE="${BACKUP_FILE%.dump}.meta"

[ -f "$BACKUP_FILE" ] || die "backup not found: $BACKUP_FILE"
[ -f "$SHA_FILE" ]    || die "checksum file not found: $SHA_FILE"
[ -f "$META_FILE" ]   || die "metadata file not found: $META_FILE"

docker inspect -f '{{.State.Running}}' "$DB_CONTAINER" 2>/dev/null | grep -qx 'true' \
  || die "container $DB_CONTAINER is not running"

log "checking sha256"
(
  cd "$BACKUP_DIR"
  sha256sum -c "$(basename "$SHA_FILE")"
) || die "checksum mismatch; restore aborted"

log "checking archive structure"
docker exec -i "$DB_CONTAINER" pg_restore --list < "$BACKUP_FILE" >/dev/null \
  || die "pg_restore --list failed; archive is invalid"

# shellcheck disable=SC1090
source "$META_FILE"

EXPECTED_ROWS="${row_count:?missing row_count in meta}"
EXPECTED_HASH="${data_hash:?missing data_hash in meta}"

query() {
  local db="$1" sql="$2"
  docker exec -e PGPASSWORD="$DB_PASSWORD" -T "$DB_CONTAINER" \
    psql -h 127.0.0.1 -U "$DB_USER" -d "$db" \
    -v ON_ERROR_STOP=1 -tAc "$sql"
}

VERIFY_DB="appdb_verify_$(date +%s)_$$"
CLEANUP_DB=1

cleanup() {
  if [[ "$CLEANUP_DB" == "1" ]]; then
    docker exec -e PGPASSWORD="$DB_PASSWORD" -T "$DB_CONTAINER" \
      psql -h 127.0.0.1 -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 \
      -c "DROP DATABASE IF EXISTS \"$VERIFY_DB\" WITH (FORCE);" \
      >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

log "creating verification database $VERIFY_DB"
docker exec -e PGPASSWORD="$DB_PASSWORD" -T "$DB_CONTAINER" \
  psql -h 127.0.0.1 -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 \
  -c "CREATE DATABASE \"$VERIFY_DB\" OWNER \"$DB_USER\";" >/dev/null \
  || die "cannot create verification database"

log "restoring archive into verification database"
if ! docker exec -e PGPASSWORD="$DB_PASSWORD" -i "$DB_CONTAINER" \
  pg_restore -h 127.0.0.1 -U "$DB_USER" -d "$VERIFY_DB" \
  --no-owner --no-privileges --exit-on-error --single-transaction \
  < "$BACKUP_FILE"; then
  die "restore into verification database failed"
fi

ACTUAL_ROWS="$(query "$VERIFY_DB" "SELECT count(*) FROM ${VERIFY_TABLE};")" \
  || die "cannot verify row count"
ACTUAL_HASH="$(query "$VERIFY_DB" "SELECT md5(coalesce(string_agg(md5(id::text || ':' || payload), '' ORDER BY id), '')) FROM ${VERIFY_TABLE};")" \
  || die "cannot verify data hash"

[[ "$ACTUAL_ROWS" == "$EXPECTED_ROWS" ]] \
  || die "row count mismatch: expected=$EXPECTED_ROWS actual=$ACTUAL_ROWS"
[[ "$ACTUAL_HASH" == "$EXPECTED_HASH" ]] \
  || die "data hash mismatch: expected=$EXPECTED_HASH actual=$ACTUAL_HASH"

log "verification passed: rows=$ACTUAL_ROWS hash=$ACTUAL_HASH"

log "restoring into target database $TARGET_DB"
if ! docker exec -e PGPASSWORD="$DB_PASSWORD" -i "$DB_CONTAINER" \
  pg_restore -h 127.0.0.1 -U "$DB_USER" -d "$TARGET_DB" \
  --clean --if-exists --no-owner --no-privileges \
  --exit-on-error --single-transaction \
  < "$BACKUP_FILE"; then
  die "restore into target database failed"
fi

TARGET_ROWS="$(query "$TARGET_DB" "SELECT count(*) FROM ${VERIFY_TABLE};")" \
  || die "cannot verify target row count"
TARGET_HASH="$(query "$TARGET_DB" "SELECT md5(coalesce(string_agg(md5(id::text || ':' || payload), '' ORDER BY id), '')) FROM ${VERIFY_TABLE};")" \
  || die "cannot verify target data hash"

[[ "$TARGET_ROWS" == "$EXPECTED_ROWS" ]] || die "target row count mismatch"
[[ "$TARGET_HASH" == "$EXPECTED_HASH" ]] || die "target data hash mismatch"

log "restore completed successfully: $TARGET_DB <- $BASENAME"
