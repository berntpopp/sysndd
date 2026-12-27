#!/bin/sh
# mysql init step of docker-compose.mcp-local.yml: restore the SysNDD dump once.
# - backup-restore-filter.awk makes the dump of the backup container restorable (it
#   explains why) and gives every view to `root`@`%`. The bootstrap container
#   connects as that account and applies pending migrations, so restored and new
#   views have one owner, as MCP_EXPECTED_VIEW_DEFINER requires.
# - The whole dump is checked and converted once before the import starts, so a
#   damaged or unsupported dump stops here and not halfway.
set -eu
DUMP="${MCP_LOCAL_DUMP_FILE:-/dump/sysndd_db.sql.gz}"
FILTER="${MCP_LOCAL_RESTORE_FILTER:-/dump/backup-restore-filter.awk}"

restorable_dump() {
  gzip -dc "$DUMP" | LC_ALL=C awk -v definer='`root`@`%`' -f "$FILTER"
}

echo "mcp-local: restoring $DUMP into ${MYSQL_DATABASE}"
gzip -t "$DUMP"
restorable_dump >/dev/null
restorable_dump | mysql --protocol=socket -uroot -p"${MYSQL_ROOT_PASSWORD}" "${MYSQL_DATABASE}"
echo "mcp-local: restore done"
