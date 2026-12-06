#!/bin/sh
# Prometheus does not expand environment variables in scrape targets, so the ports are substituted here.
sed -e "s/\${CLICKHOUSE_METRICS_PORT}/$CLICKHOUSE_METRICS_PORT/g" \
    -e "s/\${KAFKA_EXPORTER_PORT}/$KAFKA_EXPORTER_PORT/g" \
    /etc/prometheus/prometheus.yml > /tmp/prometheus.yml
exec /bin/prometheus \
    --config.file=/tmp/prometheus.yml \
    --storage.tsdb.path=/prometheus \
    --web.listen-address=":$PROMETHEUS_PORT"
