#!/usr/bin/env bash
# Runs `make db-restore-latest` and scripts/mcp-local-restore.sh with stand-ins for
# docker and mysql, and checks the SQL that would reach the database. The dump
# fixture has a table with generated columns as mariadb-dump writes it.
#
# api/tests/testthat/test-integration-backup-restore-filter.R restores the same
# fixture into a real MySQL server.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
FIXTURE="$ROOT/api/tests/testthat/fixtures/dumps/mariadb-dump.sql"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir "$WORK/bin"
cat >"$WORK/bin/mysql" <<'STUB'
#!/usr/bin/env bash
cat >"$RESTORED_SQL"
STUB
cat >"$WORK/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  info*) ;;
  ps*) echo sysndd_mysql ;;
  "run "*"ls -t "*) echo /data/202601010300.sysndd_db.sql.gz ;;
  "run "*"gzip -dc"*) gzip -dc "$DUMP_FILE" ;;
  "exec "*"SELECT COUNT"*) ;;
  # Only the dump may be imported: anything after it would change restored data.
  "exec "*"mysql -u"*)
    if [ -e "$RESTORED_SQL" ]; then echo "second import after the dump" >&2; exit 1; fi
    cat >"$RESTORED_SQL" ;;
  *) ;;
esac
STUB
chmod +x "$WORK/bin/mysql" "$WORK/bin/docker"

view='/*!50013 DEFINER=`app`@`10.0.%` SQL SECURITY INVOKER */'
{ cat "$FIXTURE"; echo "$view"; } | gzip >"$WORK/good.sql.gz"
{ sed 's/) STORED,$/) VIRTUAL,/' "$FIXTURE"; } | gzip >"$WORK/unsupported.sql.gz"
head -c 400 "$WORK/good.sql.gz" >"$WORK/cut.sql.gz"
# The dump tool died between two statements, and gzip closed the file correctly.
grep -v '^-- Dump completed' "$FIXTURE" | gzip >"$WORK/incomplete.sql.gz"

export PATH="$WORK/bin:$PATH" RESTORED_SQL="$WORK/restored.sql" DUMP_FILE

restore_make() { make -s -C "$ROOT" db-restore-latest; }
restore_mcp_local() {
  MCP_LOCAL_DUMP_FILE="$DUMP_FILE" MYSQL_DATABASE=db MYSQL_ROOT_PASSWORD=pw \
    MCP_LOCAL_RESTORE_FILTER="$ROOT/api/functions/backup-restore-filter.awk" \
    sh "$ROOT/scripts/mcp-local-restore.sh"
}

for path in restore_make restore_mcp_local; do
  DUMP_FILE="$WORK/good.sql.gz"
  rm -f "$RESTORED_SQL"
  "$path" >"$WORK/output" 2>&1 || { cat "$WORK/output" >&2; fail "$path: a valid dump was refused"; }
  if grep -Eq '^  `(active_hash|hidden_key)`.* GENERATED ALWAYS' "$RESTORED_SQL"; then
    fail "$path: rows would be loaded into generated columns"
  fi
  grep -q '^ALTER TABLE .*MODIFY COLUMN `active_hash` .* STORED, MODIFY COLUMN `hidden_key`' "$RESTORED_SQL" ||
    fail "$path: the generated definitions are not restored"
  if grep -q '`app`' "$RESTORED_SQL"; then fail "$path: kept the DEFINER of the source server"; fi
  grep -q 'SQL SECURITY INVOKER' "$RESTORED_SQL" || fail "$path: lost SQL SECURITY"

  for bad in unsupported cut incomplete; do
    DUMP_FILE="$WORK/$bad.sql.gz"
    rm -f "$RESTORED_SQL"
    if "$path" >"$WORK/output" 2>&1; then fail "$path: accepted the $bad dump"; fi
    [ ! -e "$RESTORED_SQL" ] || fail "$path: started to import the $bad dump"
  done
done

# The restored views and those of later migrations need the owner that the
# bootstrap container checks for.
owner=$(sed -n 's/^ *MCP_EXPECTED_VIEW_DEFINER: *//p' "$ROOT/docker-compose.mcp-local.yml")
DUMP_FILE="$WORK/good.sql.gz"
rm -f "$RESTORED_SQL"
restore_mcp_local >/dev/null
grep -qF "DEFINER=\`${owner%@*}\`@\`${owner#*@}\` SQL SECURITY" "$RESTORED_SQL" ||
  fail "mcp-local: restored views do not belong to $owner"

echo "restore path tests passed"
