#!/bin/sh
# Deletes consumer groups and topics of the lab.
# ClickHouse leaves a group with a delay after its Kafka table is dropped, and a group with members
# cannot be deleted (GroupNotEmptyException), so the script waits until the groups are empty.
# Usage: script/drop-kafka.sh "<groups>" "<topics>" [timeout_seconds]

GROUPS_TO_DROP="$1"
TOPICS_TO_DROP="$2"
TIMEOUT="${3:-120}"

kafka() {
    docker compose exec -T energosbyt_kafka "$@" --bootstrap-server "localhost:$KAFKA_INTERNAL_PORT"
}

busy_groups() {
    kafka kafka-consumer-groups --describe --all-groups --state 2>/dev/null \
        | awk -v groups=" $GROUPS_TO_DROP " 'index(groups, " " $1 " ") && $NF ~ /^[0-9]+$/ && $NF > 0 { print $1 }'
}

i=0
while [ -n "$(busy_groups)" ]; do
    if [ "$i" -ge "$TIMEOUT" ]; then
        echo "Consumer groups still have members after $TIMEOUT seconds: $(busy_groups)" >&2
        exit 1
    fi
    sleep 5
    i=$((i + 5))
done

existing=$(kafka kafka-consumer-groups --list 2>/dev/null)
for g in $GROUPS_TO_DROP; do
    if echo "$existing" | grep -qx "$g"; then
        kafka kafka-consumer-groups --delete --group "$g" >/dev/null || exit 1
    fi
done

for t in $TOPICS_TO_DROP; do
    kafka kafka-topics --delete --if-exists --topic "$t" || exit 1
done
