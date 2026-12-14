#!/usr/bin/env bash
# restore-test.sh: prove a pg-backup bundle restores, without touching
# any live database. Run it on a trusted machine that holds the age identity
# (your laptop), never on the VM itself.
#
# The decrypted data only lives inside a throwaway postgres container with no
# network and a tmpfs work dir; the container is removed at the end.
#
# Usage: restore-test.sh <bundle.tar.age> <age-identity-file> [postgres-image]
#   postgres-image defaults to postgres:17-alpine (prod is PostgreSQL 17).
set -Eeuo pipefail

bundle=${1:?bundle path}
identity=${2:?age identity path}
image=${3:-postgres:17-alpine}
name="pg-restore-test-$$"

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "$name" --network none --tmpfs /r:rw,mode=0700 \
  -e POSTGRES_HOST_AUTH_METHOD=trust "$image" >/dev/null
for _ in $(seq 60); do
  docker exec "$name" pg_isready -U postgres -q 2>/dev/null && break
  sleep 1
done
docker exec "$name" pg_isready -U postgres -q

age -d -i "$identity" "$bundle" | docker exec -i "$name" tar -x -C /r
docker exec "$name" sh -c 'cd /r && sha256sum -c SHA256SUMS >/dev/null' \
  && echo "bundle checksums: OK"

# Roles first (errors for roles that already exist are expected and ignored).
docker exec "$name" sh -c '[ -f /r/globals.sql ] && psql -U postgres -q -f /r/globals.sql >/dev/null 2>&1 || true'

count_sql="select format('%I.%I', n.nspname, c.relname), (xpath('/row/c/text()',
  query_to_xml(format('select count(*) as c from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r','p') and n.nspname not in ('pg_catalog','information_schema')
  order by 1"

status=0
for dump in $(docker exec "$name" sh -c 'cd /r && ls *.dump'); do
  db=${dump%.dump}
  docker exec "$name" createdb -U postgres "$db"
  if ! docker exec "$name" pg_restore -U postgres -d "$db" --no-owner --exit-on-error "/r/$dump" 2>/tmp/restore-err-$$; then
    echo "pg_restore reported errors for $db:"; sed -n '1,20p' /tmp/restore-err-$$
    status=1
  fi
  rm -f /tmp/restore-err-$$
  docker exec "$name" psql -U postgres -d "$db" -At -c "$count_sql" > "/tmp/restored-$$.txt"
  if docker exec "$name" cat "/r/$db.rowcounts.txt" | diff -q - "/tmp/restored-$$.txt" >/dev/null; then
    tables=$(wc -l < "/tmp/restored-$$.txt")
    rows=$(awk -F'|' '{s+=$2} END {print s+0}' "/tmp/restored-$$.txt")
    echo "$db: restored, $tables tables, $rows rows, all counts match the dump-time counts"
  else
    echo "$db: ROW COUNT MISMATCH"
    docker exec "$name" cat "/r/$db.rowcounts.txt" | diff - "/tmp/restored-$$.txt" | head -20
    status=1
  fi
  rm -f "/tmp/restored-$$.txt"
done

docker exec "$name" sh -c '[ -f /r/config.tar.gz ] && tar -tzf /r/config.tar.gz | wc -l' \
  | xargs -I{} echo "config archive: {} entries"
exit $status
