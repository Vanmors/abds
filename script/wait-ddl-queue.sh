#!/bin/sh
# Waits until the distributed DDL queue is processed on every node.
# Otherwise a lagging node replays DROP after the next make schema and removes fresh Keeper paths.
# Usage: script/wait-ddl-queue.sh [timeout_seconds]

TIMEOUT="${1:-60}"
i=0
while [ "$i" -lt "$TIMEOUT" ]; do
    busy=$(docker compose exec -T energosbyt_ch1 clickhouse-client --port "$CLICKHOUSE_PORT" --query \
        "SELECT count() FROM clusterAllReplicas('energosbyt', system.distributed_ddl_queue)
         WHERE status != 'Finished' AND query_create_time > now() - INTERVAL 15 MINUTE" 2>/dev/null || echo 1)
    [ "$busy" = "0" ] && exit 0
    sleep 2
    i=$((i + 2))
done
echo "DDL queue is not empty after $TIMEOUT seconds" >&2
exit 1
