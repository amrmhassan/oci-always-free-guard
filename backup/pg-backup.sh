#!/usr/bin/env bash
# pg-backup: nightly encrypted off-server backup of PostgreSQL databases
# (running in Docker) and server config to any rclone remote (e.g. a private
# Cloudflare R2 / S3 / Backblaze bucket).
#
# Safe for production: pg_dump only reads (one consistent snapshot per
# database), nothing is stopped or restarted, and it runs at low priority.
# Plaintext only ever lives in a root-only temp dir that is removed on exit.
#
# Config: /etc/default/pg-backup (see pg-backup.default.example).
# Remote credentials: rclone env vars from /etc/pg-backup/remote.env (mode 600),
# loaded by the systemd unit. Nothing secret is printed.
#
# Usage: pg-backup.sh [--dry-run]
#   --dry-run  dump, check and encrypt locally, but upload/prune nothing.
set -Eeuo pipefail
umask 077

CONFIG=${PG_BACKUP_CONFIG:-/etc/default/pg-backup}
# shellcheck source=/dev/null
. "$CONFIG"

: "${PG_CONTAINER:?set PG_CONTAINER}"
: "${PG_USER:?set PG_USER}"
: "${DATABASES:?set DATABASES (space separated)}"
: "${AGE_RECIPIENT:?set AGE_RECIPIENT (age public key)}"
: "${RCLONE_REMOTE:?set RCLONE_REMOTE, e.g. r2:pg-backups}"
: "${REMOTE_PREFIX:?set REMOTE_PREFIX, e.g. production}"
KEEP_DAILY=${KEEP_DAILY:-7}
KEEP_WEEKLY=${KEEP_WEEKLY:-4}
WEEKLY_DOW=${WEEKLY_DOW:-5}          # date +%u: 1=Mon .. 7=Sun (5 = Friday)
CONFIG_PATHS=${CONFIG_PATHS:-}       # absolute files/dirs, space separated
INCLUDE_GLOBALS=${INCLUDE_GLOBALS:-1}
WORK_DIR=${WORK_DIR:-/var/lib/pg-backup}
TAG=${TAG:-prod}

DRY_RUN=0
[[ ${1:-} == "--dry-run" ]] && DRY_RUN=1

log() { printf '%s pg-backup: %s\n' "$(date -u +%FT%TZ)" "$*"; }
die() { log "ERROR: $*"; write_status failed "$*"; exit 1; }

write_status() {
  mkdir -p "$WORK_DIR"
  printf '{"time":"%s","status":"%s","detail":"%s","object":"%s","bytes":%s}\n' \
    "$(date -u +%FT%TZ)" "$1" "${2//\"/\'}" "${OBJECT:-}" "${BYTES:-0}" \
    > "$WORK_DIR/last-status.json"
}
trap 'die "failed at line $LINENO"' ERR

[[ $AGE_RECIPIENT =~ ^age1[a-z0-9]+$ ]] || die "AGE_RECIPIENT is not an age public key"
[[ $KEEP_DAILY =~ ^[1-9][0-9]*$ && $KEEP_WEEKLY =~ ^[0-9]+$ ]] || die "bad retention values"
command -v age >/dev/null || die "age is not installed"
command -v rclone >/dev/null || die "rclone is not installed"
docker inspect -f '{{.State.Running}}' "$PG_CONTAINER" 2>/dev/null | grep -qx true \
  || die "container $PG_CONTAINER is not running"

mkdir -p "$WORK_DIR"
chmod 700 "$WORK_DIR"
tmp=$(mktemp -d "$WORK_DIR/run.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

stamp=$(date -u +%Y%m%dT%H%M%SZ)
name="backup-${TAG}-${stamp}.tar.age"
payload="$tmp/payload"
mkdir -p "$payload"

pg() {  # run a postgres client tool inside the container at low priority
  docker exec "$PG_CONTAINER" sh -c 'command -v nice >/dev/null && exec nice -n 10 "$@" || exec "$@"' sh "$@"
}

for db in $DATABASES; do
  [[ $db =~ ^[A-Za-z0-9_]+$ ]] || die "bad database name: $db"
  log "dumping $db"
  pg pg_dump -U "$PG_USER" -d "$db" -Fc -Z 6 --no-password > "$payload/$db.dump"
  [[ -s $payload/$db.dump ]] || die "empty dump for $db"
  # The archive must be readable and list table data.
  entries=$(docker exec -i "$PG_CONTAINER" pg_restore -l < "$payload/$db.dump" | grep -c 'TABLE DATA' || true)
  [[ $entries -gt 0 ]] || die "dump for $db has no table data"
  # Exact row counts at dump time, for the restore test to compare against.
  pg psql -U "$PG_USER" -d "$db" -At --no-password -v ON_ERROR_STOP=1 -c "
    select format('%I.%I', n.nspname, c.relname), (xpath('/row/c/text()',
      query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r','p') and n.nspname not in ('pg_catalog','information_schema')
    order by 1" > "$payload/$db.rowcounts.txt"
  log "$db: $(stat -c %s "$payload/$db.dump") bytes, $entries data entries"
done

if [[ $INCLUDE_GLOBALS == 1 ]]; then
  pg pg_dumpall -U "$PG_USER" --globals-only --no-password > "$payload/globals.sql"
fi

if [[ -n $CONFIG_PATHS ]]; then
  rel=()
  for p in $CONFIG_PATHS; do
    [[ $p == /* ]] || die "CONFIG_PATHS must be absolute: $p"
    if [[ -e $p ]]; then rel+=("${p#/}"); else log "warning: missing config path $p"; fi
  done
  if ((${#rel[@]})); then
    tar -C / -czf "$payload/config.tar.gz" --exclude='*.dump' --exclude='backups' "${rel[@]}"
  fi
fi

{
  echo "created_utc=$stamp"
  echo "host=$(hostname)"
  echo "databases=$DATABASES"
  echo "image_versions:"
  docker ps --format '{{.Names}} {{.Image}}' | sort
} > "$payload/manifest.txt"
(cd "$payload" && sha256sum -- * > SHA256SUMS)

tar -C "$payload" -cf - . | age -r "$AGE_RECIPIENT" -o "$tmp/$name"
rm -rf "$payload"
BYTES=$(stat -c %s "$tmp/$name")
local_sum=$(sha256sum "$tmp/$name" | cut -d' ' -f1)
log "encrypted bundle $name: $BYTES bytes"

if ((DRY_RUN)); then
  OBJECT="(dry-run) $name"
  write_status dry-run-ok "not uploaded"
  log "dry run finished, nothing uploaded"
  exit 0
fi

daily="$RCLONE_REMOTE/$REMOTE_PREFIX/daily"
weekly="$RCLONE_REMOTE/$REMOTE_PREFIX/weekly"
OBJECT="$REMOTE_PREFIX/daily/$name"

rclone copyto --s3-no-check-bucket "$tmp/$name" "$daily/$name"
# Verify by downloading it back.
rclone copyto --s3-no-check-bucket "$daily/$name" "$tmp/verify.age"
[[ $(sha256sum "$tmp/verify.age" | cut -d' ' -f1) == "$local_sum" ]] || die "uploaded object checksum mismatch"
rm -f "$tmp/verify.age"
log "uploaded and verified $OBJECT"

if [[ $(date +%u) == "$WEEKLY_DOW" && $KEEP_WEEKLY -gt 0 ]]; then
  rclone copyto --s3-no-check-bucket "$daily/$name" "$weekly/$name"
  log "weekly copy saved"
fi

prune() {  # keep the newest N correctly named objects under a prefix
  local dir=$1 keep=$2 files
  files=$(rclone lsf --files-only "$dir" | grep -E "^backup-${TAG}-[0-9]{8}T[0-9]{6}Z\.tar\.age$" | sort) || true
  local count
  count=$(printf '%s\n' "$files" | grep -c . || true)
  if ((count > keep)); then
    printf '%s\n' "$files" | head -n $((count - keep)) | while read -r f; do
      log "pruning $dir/$f"
      rclone deletefile "$dir/$f"
    done
  fi
}
prune "$daily" "$KEEP_DAILY"
((KEEP_WEEKLY > 0)) && prune "$weekly" "$KEEP_WEEKLY"

write_status ok "uploaded and verified"
log "done"
