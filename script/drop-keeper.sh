#!/bin/sh
# Removes /clickhouse/tables from Keeper, otherwise the next make schema fails with REPLICA_ALREADY_EXISTS.
# Waits for the background cleanup of DROP first: a late cleanup would remove paths of freshly created tables.
# Usage: script/drop-keeper.sh [timeout_seconds]

TIMEOUT="${1:-60}"
ch() {
    docker compose exec -T energosbyt_ch1 clickhouse-client --port "$CLICKHOUSE_PORT" --query "$1"
}
tables_left() {
    ch "SELECT count() FROM system.zookeeper WHERE path IN
        (SELECT concat('/clickhouse/tables/', name) FROM system.zookeeper WHERE path = '/clickhouse/tables')" \
        2>/dev/null || echo 1
}

i=0
while [ "$i" -lt "$TIMEOUT" ] && [ "$(tables_left)" != "0" ]; do
    sleep 2
    i=$((i + 2))
done

printf 'rmr /clickhouse/tables\ny\n' \
    | docker compose exec -T energosbyt_keeper1 clickhouse-keeper-client --host localhost --port "$KEEPER_PORT" >/dev/null 2>&1

left=$(ch "SELECT count() FROM system.zookeeper WHERE path = '/clickhouse' AND name = 'tables'")
if [ "$left" != "0" ]; then
    echo "/clickhouse/tables is still in Keeper" >&2
    exit 1
fi
