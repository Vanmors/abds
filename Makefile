.PHONY: run rund services stop clean wait schema kafka-schema gen load setup teardown streamer-start streamer-stop dashboard airflow-wait demo-orphan demo-fix
.DEFAULT_GOAL = run

export COMPOSE_ENV_FILES := .env.local
include .env.local

CH_NODES = 1 2 3 4 5 6
SHARDS = 1 2 3
TOPICS = gauges_shard1 gauges_shard2 gauges_shard3 payments_shard1 payments_shard2 payments_shard3
GROUPS = clickhouse_gauges_shard1 clickhouse_gauges_shard2 clickhouse_gauges_shard3 \
	clickhouse_payments_shard1 clickhouse_payments_shard2 clickhouse_payments_shard3

# $(call ch_client,N) runs clickhouse-client on energosbyt_chN.
ch_client = docker compose exec -T energosbyt_ch$(1) clickhouse-client --port $(CLICKHOUSE_PORT) --multiquery
CLICKHOUSE_CLIENT = $(call ch_client,1)
KAFKA = docker compose exec -T energosbyt_kafka
KAFKA_BOOTSTRAP = --bootstrap-server localhost:$(KAFKA_INTERNAL_PORT)

# Runs all services in detached mode.
run:
	docker compose up -d --build

# Runs all services without detached mode (for debugging).
rund:
	docker compose up --build

# Shows all service statuses.
services:
	docker compose ps

# Stops all running services.
stop:
	docker compose down

# Cleans up all resources including volumes.
clean:
	docker compose down -v

# Waits until all ClickHouse nodes accept queries and Keeper is reachable (up to 120 seconds each),
# otherwise ON CLUSTER DDL fails by timeout.
wait:
	@for n in $(CH_NODES); do \
		for i in $$(seq 1 120); do \
			$(call ch_client,$$n) --query "SELECT 1" >/dev/null 2>&1 && break; \
			[ $$i -eq 120 ] && { echo "energosbyt_ch$$n is not ready" >&2; exit 1; }; \
			sleep 1; \
		done; \
	done
	@for i in $$(seq 1 120); do \
		$(CLICKHOUSE_CLIENT) --query "SELECT count() FROM system.zookeeper WHERE path = '/'" >/dev/null 2>&1 && exit 0; \
		sleep 1; \
	done; \
	echo "Keeper is not ready" >&2; exit 1

# Waits until the Airflow API server, scheduler and dag-processor are healthy (up to 5 minutes).
# /healthz is not suitable: in Airflow 3 it returns the UI page with status 200.
airflow-wait:
	@for i in $$(seq 1 100); do \
		curl -fs http://localhost:$(AIRFLOW_PORT)/api/v2/monitor/health 2>/dev/null \
			| python3 script/airflow-healthy.py && { echo "Airflow is ready: http://localhost:$(AIRFLOW_PORT)"; exit 0; }; \
		sleep 3; \
	done; \
	echo "Airflow is not ready" >&2; exit 1

# Creates the database, replicated tables and their Distributed wrappers on the whole cluster.
schema: wait
	$(CLICKHOUSE_CLIENT) < sql/table_init.sql

# Creates the topics and, on the first replica of each shard (ch1, ch3, ch5), Kafka tables with views.
kafka-schema: wait
	@for t in $(TOPICS); do \
		$(KAFKA) kafka-topics $(KAFKA_BOOTSTRAP) --create --if-not-exists --topic $$t \
			--partitions 1 --replication-factor 1 || exit 1; \
	done
	@for s in $(SHARDS); do \
		echo "kafka schema on energosbyt_ch$$((2 * s - 1))"; \
		sed -e "s/__SHARD__/$$s/g" -e "s/__KAFKA_PORT__/$(KAFKA_INTERNAL_PORT)/g" sql/kafka_init.sql | $(call ch_client,$$((2 * s - 1))) || exit 1; \
	done

# Generates datasets into data/.
gen:
	python3 generator/generate.py --out data

# fact_meter_readings and fact_payments come only from Kafka.
TABLES = dim_realty dim_gauges dim_tariffs dim_users fact_gauge_bindings fact_invoice

# Loads datasets from data/ through the Distributed wrappers. Each table is truncated on the whole cluster first,
# so reloading does not duplicate rows.
load: wait
	@for t in $(TABLES); do \
		test -f data/$$t.csv || { echo "data/$$t.csv not found, run make gen" >&2; exit 1; }; \
		echo "loading $$t"; \
		$(CLICKHOUSE_CLIENT) --query "TRUNCATE TABLE $(CLICKHOUSE_DATABASE).$$t ON CLUSTER energosbyt SYNC" >/dev/null || exit 1; \
		$(CLICKHOUSE_CLIENT) --distributed_foreground_insert=1 --deduplicate_insert=disable \
			--query "INSERT INTO $(CLICKHOUSE_DATABASE).$${t}_dist FORMAT CSVWithNames" < data/$$t.csv || exit 1; \
	done

# Creates the schema, generates and loads data. Requires running cluster (make run).
setup: schema kafka-schema gen load

# Returns the cluster to its initial state. Order matters:
# Kafka tables first (a group with an active consumer cannot be deleted), then tables ON CLUSTER,
# then Keeper paths (otherwise the next make schema fails with REPLICA_ALREADY_EXISTS), then topics and groups.
teardown: wait
	@for s in $(SHARDS); do \
		sed "s/__SHARD__/$$s/g" sql/kafka_drop.sql | $(call ch_client,$$((2 * s - 1))) || exit 1; \
	done
	$(CLICKHOUSE_CLIENT) < sql/table_drop.sql >/dev/null
	@CLICKHOUSE_PORT=$(CLICKHOUSE_PORT) ./script/wait-ddl-queue.sh
	@CLICKHOUSE_PORT=$(CLICKHOUSE_PORT) KEEPER_PORT=$(KEEPER_PORT) ./script/drop-keeper.sh
	@KAFKA_INTERNAL_PORT=$(KAFKA_INTERNAL_PORT) ./script/drop-kafka.sh "$(GROUPS)" "$(TOPICS)"

# Adds a payment without an invoice to November 2023: clear the November run, it takes the quarantine branch.
demo-orphan:
	$(CLICKHOUSE_CLIENT) < sql/demo_orphan.sql

# Removes the payment added by demo-orphan: clear the November run, it takes the publish branch again.
demo-fix:
	$(CLICKHOUSE_CLIENT) < sql/demo_fix.sql >/dev/null

# Rebuilds the Grafana dashboard JSON from configs/grafana/queries/*.sql.
# Grafana reads only the JSON, so it stays committed; run this after editing a query.
dashboard:
	python3 script/build-dashboard.py

streamer-start:
	docker compose --profile streamer up -d --build --force-recreate streamer

# Stops the Kafka producer.
streamer-stop:
	docker compose --profile streamer rm -sf streamer
