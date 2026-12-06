# Сценарии лабы 2 и самопроверка

Ниже команды и то, что они показали на живом стеке после `make run`, `make setup` и полного прогона продюсера
(`make streamer-start`, 356 с, затем lag 0). Запускать из корня репозитория.

```bash
CH() { docker compose exec -T energosbyt_ch1 clickhouse-client --query "$1"; }
PRODUCE() { docker compose exec -T energosbyt_kafka kafka-console-producer --bootstrap-server localhost:9092 --topic "$1"; }
```

`clusterAllReplicas(...)` с `GROUP BY host` не выводит узлы без строк, поэтому для проверок «где лежит строка»
используется `countIf`: так видны и нули.

## 1. Показание легло на свой шард

Объект 1 по правилу `(1 - 1) % 3 + 1 = 1` пишется в `gauges_shard1`. Дата 2026-11-01 вне периода продюсера,
поэтому строка однозначно наша.

```bash
echo '{"realty_id": 1, "user_id": 1, "tariff_id": 1, "gauge_id": 1, "reading_date": "2026-11-01", "day_kw": 1250, "night_kw": 300, "created_at": "2026-11-01 20:00:00"}' \
  | PRODUCE gauges_shard1
CH "SELECT hostName() AS host, countIf(realty_id = 1 AND reading_date = '2026-11-01') AS rows
    FROM clusterAllReplicas('energosbyt', energosbyt.fact_meter_readings) GROUP BY host ORDER BY host"
```

```
energosbyt_ch1	1
energosbyt_ch2	1
energosbyt_ch3	0
energosbyt_ch4	0
energosbyt_ch5	0
energosbyt_ch6	0
```

Строка появилась в `fact_meter_readings_dist` примерно через 2 с. Kafka-таблица `ch1` вставила её в локальную
таблицу, `ch2` получил копию репликацией, на шардах 2 и 3 строки нет.

## 2. Репликация внутри шарда

```bash
CH "SELECT hostName() AS host, count() AS rows
    FROM clusterAllReplicas('energosbyt', energosbyt.fact_meter_readings) GROUP BY host ORDER BY host"
```

```
energosbyt_ch1	366065
energosbyt_ch2	366065
energosbyt_ch3	364968
energosbyt_ch4	364968
energosbyt_ch5	364968
energosbyt_ch6	364968
```

Счётчики первой и второй реплики каждого шарда совпадают. На шарде 1 на один объект больше (334 против 333)
и контрольное сообщение из сценария 1.

## 3. Корректировка из потока

То же показание за ту же дату с более поздним `created_at`:

```bash
echo '{"realty_id": 1, "user_id": 1, "tariff_id": 1, "gauge_id": 1, "reading_date": "2026-11-01", "day_kw": 1260, "night_kw": 305, "created_at": "2026-11-01 21:00:00"}' \
  | PRODUCE gauges_shard1
CH "SELECT reading_date, day_kw, night_kw, created_at FROM energosbyt.fact_meter_readings_dist
    WHERE realty_id = 1 AND reading_date = '2026-11-01' ORDER BY created_at"
CH "SELECT reading_date, day_kw, night_kw, created_at FROM energosbyt.fact_meter_readings_dist FINAL
    WHERE realty_id = 1 AND reading_date = '2026-11-01'"
```

```
-- без FINAL: обе версии, пока не прошло слияние
2026-11-01	1250	300	2026-11-01 20:00:00
2026-11-01	1260	305	2026-11-01 21:00:00
-- FINAL: одна строка, побеждает поздний created_at
2026-11-01	1260	305	2026-11-01 21:00:00
```

Обе версии лежат на одном шарде (ключ шардирования по `realty_id`), поэтому `ReplacingMergeTree` их схлопывает,
а `FINAL` поверх `_dist` выполняется на каждом шарде отдельно и даёт верный ответ.

## 4. Сервис лабы 1 работает на кластере

```bash
curl 'localhost:8081/realty/1/readings?date_from=2026-10-31&date_to=2026-11-01'
```

```json
{"readings":[{"reading_date":"2026-10-31","user_id":1,"tariff_id":1,"gauge_id":1,"day_kw":24836,"night_kw":5470},
             {"reading_date":"2026-11-01","user_id":1,"tariff_id":1,"gauge_id":1,"day_kw":1260,"night_kw":305}],"count":2}
```

Одна строка за дату, корректировка из потока учтена. Остальные эндпоинты и ошибки 400/404 есть
в [api/energosbyt.http](../api/energosbyt.http).

## 5. Отказ второй реплики

Останавливаем `ch2` (вторая реплика шарда 1), пишем 5 показаний объекта 4 (`(4 - 1) % 3 + 1 = 1`),
поднимаем `ch2`:

```bash
docker compose stop energosbyt_ch2
for d in 02 03 04 05 06; do
  echo "{\"realty_id\": 4, \"user_id\": 4, \"tariff_id\": 1, \"gauge_id\": 4, \"reading_date\": \"2026-11-$d\", \"day_kw\": 2000, \"night_kw\": 500, \"created_at\": \"2026-11-$d 20:00:00\"}"
done | PRODUCE gauges_shard1
CH "SELECT hostName() AS host, countIf(realty_id = 4 AND reading_date >= '2026-11-02') AS new_rows, count() AS total
    FROM clusterAllReplicas('energosbyt', energosbyt.fact_meter_readings)
    WHERE shardNum() = 1 GROUP BY host ORDER BY host SETTINGS skip_unavailable_shards = 1"

docker compose start energosbyt_ch2
docker compose exec -T energosbyt_ch2 clickhouse-client --query "SYSTEM SYNC REPLICA energosbyt.fact_meter_readings"
CH "SELECT hostName() AS host, countIf(realty_id = 4 AND reading_date >= '2026-11-02') AS new_rows, count() AS total
    FROM clusterAllReplicas('energosbyt', energosbyt.fact_meter_readings) GROUP BY host ORDER BY host"
```

```
-- ch2 остановлен: поток пишется на ch1, _dist отдаёт все 5 строк
energosbyt_ch1	5	366071
-- ch2 запущен: догнал ch1 по логу репликации
energosbyt_ch1	5	366071
energosbyt_ch2	5	366071
energosbyt_ch3	0	364968
energosbyt_ch4	0	364968
energosbyt_ch5	0	364968
energosbyt_ch6	0	364968
```

Kafka читает только `ch1`, поэтому остановка `ch2` поток не прерывает. После старта `ch2` скачивает
пропущенные куски с `ch1` по записям в логе репликации в Keeper.

## 6. Платежи и собираемость

```bash
CH "SELECT (SELECT sum(price) FROM energosbyt.fact_payments_dist) AS paid,
           (SELECT sum(price) FROM energosbyt.fact_invoice_dist) AS charged,
           round(100 * paid / charged, 1) AS pct"
CH "SELECT realty_id, invoice_deadline, count() AS payments, sum(price) AS paid
    FROM energosbyt.fact_payments_dist GROUP BY realty_id, invoice_deadline ORDER BY payments DESC LIMIT 5"
CH "SELECT count() AS unpaid_invoices FROM energosbyt.fact_invoice_dist AS i
    GLOBAL LEFT ANTI JOIN (SELECT DISTINCT realty_id, invoice_deadline FROM energosbyt.fact_payments_dist) AS p
    ON p.realty_id = i.realty_id AND p.invoice_deadline = i.deadline"
```

```
4744982478	5468963260	86.8
398	2026-11-10	3	131378
615	2026-01-10	3	79632
160	2026-03-10	3	96509
578	2025-05-10	3	54180
365	2024-03-10	3	105627
3504
```

Оплачено больше нуля и меньше начисленного, собираемость 86.8%, это же число на панели «Собираемость за период».
Есть счета с тремя платежами (частичная оплата) и 3 504 счёта без платежей. В JOIN двух `_dist`-таблиц нужен
`GLOBAL`, иначе ClickHouse отклоняет запрос (`distributed_product_mode = 'deny'`).

## 7. Потребление читается со всех шардов

Запрос панели «Потребление по месяцам» (`configs/grafana/queries/consumption_by_month.sql`) после полного
прогона продюсера вернул 36 строк, 2023-11 … 2026-10. Это же показал запрос панели через API Grafana
(`/api/ds/query`).

Контрольные сообщения сценариев 1, 3 и 5 датированы 2026-11, поэтому после них на панели появляется 37-й месяц.
Значения в них условные (1260 кВт·ч на счётчике, который накопил больше 30 000), поэтому расход за этот месяц
отрицательный. На чистом прогоне (`make teardown`, `make setup`, `make streamer-start`) месяцев ровно 36.

## Самопроверка из задания

**Данные на трёх шардах** (`cluster()` берёт по одной реплике каждого шарда):

```
energosbyt_ch1	366071
energosbyt_ch4	364968
energosbyt_ch6	364968
```

**Kafka-таблицы**: шесть таблиц, только на первых репликах, шесть разных групп.

```bash
CH "SELECT hostName() AS host, name,
           extract(engine_full, 'kafka_topic_list = ''([^'']+)''') AS topic,
           extract(engine_full, 'kafka_group_name = ''([^'']+)''') AS grp
    FROM clusterAllReplicas('energosbyt', system.tables)
    WHERE database = 'energosbyt' AND engine = 'Kafka' ORDER BY host, name"
```

```
energosbyt_ch1	kafka_gauge_readings_shard1	gauges_shard1	clickhouse_gauges_shard1
energosbyt_ch1	kafka_payments_shard1	payments_shard1	clickhouse_payments_shard1
energosbyt_ch3	kafka_gauge_readings_shard2	gauges_shard2	clickhouse_gauges_shard2
energosbyt_ch3	kafka_payments_shard2	payments_shard2	clickhouse_payments_shard2
energosbyt_ch5	kafka_gauge_readings_shard3	gauges_shard3	clickhouse_gauges_shard3
energosbyt_ch5	kafka_payments_shard3	payments_shard3	clickhouse_payments_shard3
```

**Lag после `make streamer-stop`** (`kafka-consumer-groups --describe` по каждой группе):

```
clickhouse_gauges_shard1   gauges_shard1   current=377157 end=377157 lag=0
clickhouse_gauges_shard2   gauges_shard2   current=376008 end=376008 lag=0
clickhouse_gauges_shard3   gauges_shard3   current=375835 end=375835 lag=0
clickhouse_payments_shard1 payments_shard1 current=13573  end=13573  lag=0
clickhouse_payments_shard2 payments_shard2 current=13594  end=13594  lag=0
clickhouse_payments_shard3 payments_shard3 current=13439  end=13439  lag=0
```

Сообщений в топиках показаний больше, чем строк в таблице: продюсер шлёт и ошибочное показание, и его
корректировку, а `ReplacingMergeTree` оставляет одну строку на (объект, дату).

**Топология** (`system.clusters`): 3 шарда по 2 реплики.

```
1	1	energosbyt_ch1
1	2	energosbyt_ch2
2	1	energosbyt_ch3
2	2	energosbyt_ch4
3	1	energosbyt_ch5
3	2	energosbyt_ch6
```

**Здоровье реплик** (`system.replicas` на всех узлах): нет readonly-таблиц, задержка 0, очередь пуста,
у каждой таблицы 2 активные реплики.
