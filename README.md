# Энергосбыт

[![labs](https://github.com/Vanmors/abds/actions/workflows/energosbyt.lab.yml/badge.svg)](https://github.com/Vanmors/abds/actions/workflows/energosbyt.lab.yml)

Лабораторные работы курса «Архитектура систем обработки больших данных» на схеме «звезда»
энергосбытовой компании:

- **Лаба 1**: SCD 1/2/3 в ClickHouse, HTTP-сервис на Java 21 (Javalin, virtual threads, ClickHouse client-v2).
- **Лаба 2**: кластер ClickHouse 3 шарда × 2 реплики с тремя узлами Keeper, приём показаний и платежей
  из Kafka по шардам, сервис читает через Distributed-обёртки, дашборд Grafana.
- **Лаба 3**: Apache Airflow, DAG `energosbyt_billing` каждый месяц пересобирает витрину собираемости платежей
  и откладывает платежи без счёта в карантин.

## Запуск

```bash
make run              # кластер, Kafka, Prometheus, Grafana и приложение в docker compose
make setup            # schema + kafka-schema + gen + load (нужен make run)
curl -i localhost:8082/ping
make airflow-wait     # Airflow: http://localhost:8081 (admin / admin)
make streamer-start   # продюсер в фоне: показания и платежи за 2023-11-01..2026-10-31, ~6 минут
# дашборд: http://localhost:3000 (admin / admin), Kafka UI: http://localhost:8080
make streamer-stop
make teardown         # таблицы, пути в Keeper, топики и consumer groups
make stop
```

| Цель | Что делает |
| --- | --- |
| `make gen` | `generator/generate.py` пишет CSV в `data/` (только стандартная библиотека, фиксированный seed, ~5 с) |
| `make schema` | `sql/table_init.sql`: база, 10 реплицируемых таблиц и 10 обёрток `*_dist`, всё `ON CLUSTER energosbyt` |
| `make kafka-schema` | 6 топиков (`kafka-topics --create`) и `sql/kafka_init.sql` на `ch1`, `ch3`, `ch5` |
| `make load` | справочники и счета из `data/` через `*_dist` (показания и платежи приходят только из Kafka) |
| `make setup` | `schema`, `kafka-schema`, `gen`, `load`; ~30 с |
| `make teardown` | Kafka-таблицы, `sql/table_drop.sql` (`ON CLUSTER ... SYNC`), пути `/clickhouse` в Keeper, топики и группы; ~100 с |
| `make airflow-wait` | ждёт, пока API-сервер, scheduler и dag-processor Airflow будут готовы |
| `make demo-orphan` / `make demo-fix` | добавить в ноябрь 2023 платёж без счёта / удалить его мутацией |
| `make streamer-start` / `make streamer-stop` | запустить продюсер в фоне / остановить |
| `make dashboard` | собрать JSON дашборда из `configs/grafana/queries/*.sql` |

Все настройки берутся из `.env.local`, литеральных портов в `docker-compose.yml` нет. ClickHouse и внутри
контейнера слушает `CLICKHOUSE_HTTP_PORT` и `CLICKHOUSE_PORT` (конфиги читают их через `from_env`), поэтому
порты на хосте и в контейнере совпадают. `.env` это симлинк на `.env.local`, а не отдельный файл настроек:
docker compose читает `.env` автоматически, поэтому шаги CI, которые вызывают `docker compose logs` и
`docker compose down -v` без `--env-file`, тоже получают переменные.

Приложение слушает `APP_PORT=8082`: порт 8080 по заданию занимает Kafka UI, 8081 занимает Airflow.

## Кластер

| Сервис | Назначение | Конфиг |
| --- | --- | --- |
| `energosbyt_ch1` … `energosbyt_ch6` | 3 шарда по 2 реплики: шард N это `ch(2N-1)` и `ch(2N)` | `configs/clickhouse/` |
| `energosbyt_keeper1` … `energosbyt_keeper3` | кворум ClickHouse Keeper (Raft) | `configs/keeper/N.xml` |
| `energosbyt_kafka` | Kafka в режиме KRaft, автосоздание топиков, 1 партиция | `docker-compose.yml` |
| `energosbyt_kafka_ui`, `energosbyt_kafka_exporter` | веб-интерфейс и метрики Kafka | |
| `prometheus`, `grafana` | метрики и дашборд | `configs/prometheus/`, `configs/grafana/` |
| `energosbyt_airflow` | API-сервер с UI, scheduler и dag-processor, DAG'и из `dags/` | `build/airflow/`, `configs/airflow/` |
| `energosbyt_airflow_db` | PostgreSQL, база метаданных Airflow | `docker-compose.yml` |
| `app` | HTTP-сервис | `Dockerfile` |
| `streamer` | продюсер, профиль `streamer`, запускается только `make streamer-start` | тот же образ, другой main |

- `configs/clickhouse/remote-servers.xml`: кластер `energosbyt`, 3 шарда по 2 реплики, `internal_replication = true`
  (Distributed пишет в одну реплику шарда, вторую догоняет репликация), подключение к трём узлам Keeper.
- `configs/clickhouse/macros/N.xml`: `{shard}` и `{replica}` узла. Путь таблицы в Keeper
  `/clickhouse/tables/{shard}/<таблица>`: реплики одного шарда делят путь, разные шарды нет.
- `configs/clickhouse/prometheus.xml`: встроенный экспортер метрик на `:9363/metrics`, у Keeper такой же.
- Keeper хранит только метаданные: лог репликации, списки кусков, хэши дедупликации вставок, очередь `ON CLUSTER`.
  Сами куски реплика скачивает с соседней реплики. Три узла переживают отказ одного: запись подтверждает
  большинство (2 из 3). При потере кворума реплицируемые таблицы становятся readonly, `SELECT` работает.

**Ресурсы.** 17 контейнеров на ноутбуке и на раннере GitHub Actions:

- у каждого узла ClickHouse `mem_limit: 1g`;
- `configs/clickhouse/low-resources.xml` отключает системные логи, которые без запросов пишутся каждые несколько
  секунд на всех шести узлах и постоянно мержатся (`metric_log`, `asynchronous_metric_log`, `trace_log` и др.),
  и снижает уровень логирования до `information`. `query_log`, `part_log` и `text_log` оставлены для отладки,
  экспортер Prometheus читает метрики из памяти и от этих таблиц не зависит;
- healthcheck ClickHouse это `wget` на `/ping`: каждые 2 с во время старта, потом раз в 10 с. Раньше каждые 2 с
  на шести узлах запускался `clickhouse-client`, это давало заметную постоянную нагрузку;
- Prometheus опрашивает цели раз в 15 с.

В простое шесть узлов ClickHouse вместе занимают около 27% одного ядра, под потоком продюсера 30-50%.

## Схема

| Таблица | Движок | Ключ сортировки | Партиция | Почему |
| --- | --- | --- | --- | --- |
| `dim_realty` | `ReplicatedMergeTree` | `id` | нет | поиск по id, 1 000 строк |
| `dim_gauges` | `ReplicatedMergeTree` | `id` | нет | поиск по id |
| `dim_users` | `ReplicatedReplacingMergeTree(updated_at)` | `id` | нет | одна актуальная строка на собственника (SCD 1 и SCD 3) |
| `dim_tariffs` | `ReplicatedReplacingMergeTree(updated_at)` | `(id, valid_from)` | нет | каждая версия имеет свой ключ (SCD 2); закрытие версии перезаписывает тот же ключ с более новым `updated_at` |
| `fact_gauge_bindings` | `ReplicatedVersionedCollapsingMergeTree(sign, version)` | `(realty_id, gauge_id)` | нет | поиск по объекту; строка аннулирования повторяет ключ и версию установки |
| `fact_meter_readings` | `ReplicatedReplacingMergeTree(created_at)` | `(realty_id, reading_date)` | `toYear(reading_date)` | одно значение на объект и дату, побеждает более поздний `created_at` |
| `fact_invoice` | `ReplicatedMergeTree` | `(realty_id, created_at)` | нет | страница счетов объекта, отсортированная по дате |
| `fact_payments` | `ReplicatedMergeTree` | `(realty_id, created_at)` | нет | страница платежей объекта по дате, как у счетов; ~40 000 строк, партиции не нужны |
| `mart_billing` | `ReplicatedMergeTree` | `(billing_month, realty_id)` | `toYYYYMM(billing_month)` | витрина собираемости: строка на объект за месяц, DAG пересобирает её по одной партиции |
| `bad_payments` | `ReplicatedMergeTree` | `(realty_id, invoice_deadline, created_at)` | `toYYYYMM(dateSub(MONTH, 1, invoice_deadline))` | карантин платежей без счёта |

Поверх каждой таблицы создана обёртка `<таблица>_dist` на движке `Distributed`.

- Каждый запрос API фильтрует по префиксу ключа сортировки, поэтому читаются только гранулы одного объекта.
- `ReplacingMergeTree` схлопывает дубли только внутри партиции. Партиция показаний считается от `reading_date`,
  а он входит в ключ, поэтому корректировка всегда попадает в ту же партицию, что и исходная строка.
  Партиции по годам держат число parts небольшим (4 партиции на 3 года).
- `mart_billing`: месяц стоит первым в ключе, потому что витрину читают за месяц, а `realty_id` вторым,
  чтобы внутри месяца быстро находить объект. Партиция на месяц позволяет пересобрать его через `DROP PARTITION`,
  не трогая остальные.
- `bad_payments`: сироту ищут по объекту и сроку счёта, это и есть ключ. Партиция считается по месяцу счёта,
  поэтому её идентификатор совпадает с партицией `mart_billing`, и повтор прогона заменяет карантин месяца,
  а не дублирует его.
- Справочники маленькие, партиционирование только добавило бы parts.

### Ключи шардирования

| Таблицы | Ключ | Почему |
| --- | --- | --- |
| все `fact_*`, `mart_billing`, `bad_payments` | `(realty_id - 1) % 3` | задан заданием и совпадает с правилом выбора топика продюсером: объект 1 на шарде 1, объект 2 на шарде 2 |
| все `dim_*` | `(id - 1) % 3` | то же правило по `id` |

Почему справочники шардируются тем же правилом:

- `ReplacingMergeTree` и `VersionedCollapsingMergeTree` схлопывают версии только внутри одного узла. Ключ по `id`
  кладёт все версии собственника или тарифа на один шард, поэтому `FINAL` поверх `_dist` даёт верный ответ.
- В данных `user_id = realty_id`, а исходный счётчик объекта имеет `id = realty_id`, поэтому объект, его
  собственник, первый счётчик и все его факты лежат на одном шарде. Примеры из `docs/scd-scenarios.md` можно
  проверять локальными таблицами `ch1`.
- Справочники маленькие (1 000 строк), чтение через `_dist` с трёх шардов ничего не стоит. Тариф один
  (`id = 1`), поэтому все 3 его версии лежат на шарде 1, для SCD 2 это и нужно.

Ключ `rand()` для справочников не подходит: версии одной строки разошлись бы по шардам и перестали схлопываться.

### FINAL

`ReplacingMergeTree` и `VersionedCollapsingMergeTree` схлопывают строки при фоновых слияниях, в неизвестный
момент. Запросы, которым нужна актуальная версия, используют `FINAL`:

- `dim_users`, `fact_meter_readings`, поиск версии `dim_tariffs` по дате: `FINAL` (важно, какая версия вернётся);
- проверки существования (`SELECT 1 ... LIMIT 1`): без `FINAL`, любая версия доказывает, что строка есть;
- `fact_gauge_bindings`: `GROUP BY gauge_id, version HAVING sum(sign) > 0`, результат верен до и после слияний;
- таблицы на `MergeTree`: `FINAL` неприменим.

На кластере `FINAL` поверх `_dist` выполняется на каждом шарде отдельно. Это верно, потому что все версии
одного ключа лежат на одном шарде (см. ключи шардирования).

### Почему VersionedCollapsingMergeTree для привязок счётчиков

`ReplacingMergeTree` с ключом `realty_id` был бы проще (одна вставка, без чтения перед записью), но без
отдельного признака удаления он не умеет аннулировать установку без замены, а его состояние видно только
через `FINAL` или `argMax`. С `sign` аннулирование это обычная вставка, а `sum(sign)` даёт состояние без
схлопывания при чтении.

## Загрузка и повторный `make load`

`make load` загружает справочники, привязки и счета через `*_dist`, ClickHouse сам раскладывает строки по шардам
и реплицирует их. Для каждой таблицы:

1. `TRUNCATE TABLE ... ON CLUSTER energosbyt SYNC` очищает таблицу на всех шардах;
2. `INSERT INTO <таблица>_dist FORMAT CSVWithNames` с настройками:
   - `distributed_foreground_insert=1`: вставка возвращается, когда строки уже на шардах;
   - `deduplicate_insert=disable`: `TRUNCATE` не очищает хэши дедупликации вставок в Keeper, а генератор
     детерминирован, поэтому без этой настройки повторная вставка того же блока молча отбрасывается и шард
     остаётся пустым. Начиная с ClickHouse 26.x эта настройка перекрывает старую `insert_deduplicate`.

Повторный `make load` без очистки даёт те же данные без дублей в любом движке: проверено тремя запусками подряд,
все шесть узлов полные.

## Kafka

| Поток | Топики | Kafka-таблица на `ch1` / `ch3` / `ch5` | Группа | MV пишет в |
| --- | --- | --- | --- | --- |
| показания | `gauges_shardN` | `kafka_gauge_readings_shardN` | `clickhouse_gauges_shardN` | `fact_meter_readings` |
| платежи | `payments_shardN` | `kafka_payments_shardN` | `clickhouse_payments_shardN` | `fact_payments` |

- Kafka-таблицы и MV создаются не `ON CLUSTER`, а на первой реплике каждого шарда (`sql/kafka_init.sql`, номер
  шарда подставляет Makefile). Если бы топик читали обе реплики, каждая вставила бы строки, и репликация
  доставила бы копии обеих вставок. Вторая реплика получает данные репликацией.
- MV пишет в локальную таблицу узла, а не в `_dist`: топик шарда уже содержит только объекты этого шарда.
- Новая consumer group начинает с конца топика, поэтому продюсер запускается после `make kafka-schema`.

### Продюсер

Java, пакет `com.vanmors.abds.streamer`, сервис `streamer` в compose (тот же образ, что и приложение).
`make streamer-start` собирает образ и запускает контейнер в фоне, на хосте нужен только Docker.

- Читает `data/fact_meter_readings.csv` (корректировки уже в CSV: ошибочное показание и исправление
  с более поздним `created_at`) и `data/fact_invoice.csv`.
- Платежи генерирует по счетам с `Random(42)`: 10% счетов без оплаты; 15% частично, 2-3 платежами на 50-99% суммы,
  до 20 дней после срока; 5% одним платежом с переплатой 1-10%; остальные одним платежом на всю сумму.
  Полные платежи и переплаты приходят между выставлением счёта и сроком оплаты.
- Идёт по дням: показания дня, затем платежи дня, 300 мс на день периода; весь период за ~6 минут.
- Топик выбирается по `(realty_id - 1) % 3 + 1`, тому же правилу, что и ключ шардирования.
- Батчинг на стороне клиента Kafka: `linger.ms=50`, `batch.size=256KB`, сжатие `lz4`.
- `make streamer-stop` останавливает контейнер, shutdown hook дожидается отправки буфера (`flush`).
  `streamer-start` всегда пересоздаёт контейнер: `make stop` не удаляет сервисы профиля `streamer`, и старый
  контейнер ссылался бы на удалённую сеть.

Полный прогон: 1 128 993 сообщения показаний и 40 606 платежей за 356 с, через 8 с после окончания lag всех
шести групп 0. В таблице 1 096 000 показаний: корректировки схлопнуты `ReplacingMergeTree`.

## API

| Метод | Путь | Примечания |
| --- | --- | --- |
| GET | `/ping` | 200, пустое тело |
| GET | `/users/{id}` | |
| PATCH | `/users/{id}` | `fio` и/или `phone`; 204 |
| GET | `/realty/{id}` | |
| POST | `/realty/{id}/readings` | все поля обязательны; объект, собственник, счётчик и тариф должны существовать; 201 |
| GET | `/realty/{id}/readings?date_from=&date_to=` | оба обязательны, границы включительно; одно значение на дату |
| GET | `/realty/{id}/invoices?limit=10&offset=0` | сначала новые; `count` это общее число счетов |
| GET | `/realty/{id}/payments?limit=10&offset=0` | лаба 2: сначала новые; `count` это общее число платежей |
| GET | `/tariffs?date=` | версия с `valid_from <= date < valid_to` |
| POST | `/realty/{id}/gauges` | аннулирует активную установку и устанавливает счётчик; 201 |

Все запросы читают через `*_dist`. Эндпоинты записи из лабы 1 оставлены и пишут тоже через `*_dist`: клиент
ClickHouse передаёт `distributed_foreground_insert=1`, поэтому чтение сразу после записи видит строку.
Показания и платежи в лабе 2 приходят из Kafka, `POST /readings` нужен только для сценариев лабы 1.

Платежи сортируются по `created_at DESC`, при равенстве по `invoice_deadline DESC, price DESC`, чтобы страницы
не перемешивались.

Ошибки в формате `{"message": "..."}`: 400 `invalid "<name>" field` / `invalid "<name>" parameter`, 404 `Not found`.
Валидация выполняется до поиска сущностей, поэтому невалидный ввод даёт 400, даже если сущности нет.
Два текста в задании не определены: `"fio" or "phone" field is required` (пустой PATCH) и
`invalid request body` (тело не JSON-объект). Перевёрнутый период сообщается как ошибка `date_from`.

Структура кода: `controller` (HTTP, валидация) → `service` (правила SCD) → `repository` (SQL), связывание вручную в `App`.

## Дашборд

Grafana провижинится из репозитория (`configs/grafana/provisioning`): источники Prometheus и ClickHouse
(плагин `grafana-clickhouse-datasource` ставится через `GF_PLUGINS_PREINSTALL`) и дашборд
`configs/grafana/dashboards/energosbyt.json`. За основу взят дашборд семинара 5 (метрики кластера, Keeper,
репликация, Kafka), сверху добавлен ряд «Бизнес-метрики (ClickHouse)».

| Панель | Источник | Что показывает |
| --- | --- | --- |
| Реплики, Киперы | Prometheus `up` | 6 узлов ClickHouse и 3 Keeper живы |
| Consumer Lag | Prometheus `kafka_consumergroup_lag` | отставание шести групп `clickhouse_(gauges\|payments)_shard1..3` |
| Потребление по месяцам | ClickHouse | кВт·ч по месяцам за весь период со всех шардов |
| Распределение по шардам | ClickHouse | показания по шардам (`_shard_num` обёртки `_dist`) |
| Собираемость по месяцам | ClickHouse | начислено и оплачено по месяцу счёта, в рублях |
| Топ объектов по потреблению | ClickHouse | 10 объектов с наибольшим расходом за последний месяц в данных |
| Собираемость за период, Данные потока | ClickHouse | процент оплаты и число строк, пришедших из Kafka |

- Показания накопительные, новый счётчик начинает с нуля. Поэтому расход за месяц считается как разница
  последнего показания счётчика `(realty_id, gauge_id)` в месяце и в предыдущем месяце, а не как `sum(day_kw)`.
  Результат совпадает с расходом в счетах, кроме первого дня после установки счётчика (до него показаний нет).
- Месяц собираемости это месяц срока оплаты минус один: счёт за декабрь оплачивается до 10 января.
- Бизнес-панели это barchart, а не timeseries: диапазон дашборда `now-30m` отрезал бы данные 2023-2026.

**SQL бизнес-панелей** лежит в `configs/grafana/queries/*.sql`. JSON не умеет многострочные строки, поэтому
`make dashboard` (`script/build-dashboard.py`) подставляет эти файлы в `rawSql` панелей (соответствие
панель → файл в `PANEL_QUERIES`). JSON при этом не генерируется: он остаётся исходником дашборда (раскладка,
типы панелей, Prometheus-панели), скрипт меняет в нём только SQL. Удалять JSON нельзя, без него `make dashboard`
завершится ошибкой. Grafana читает только JSON и перечитывает его примерно раз в 10 с.
После правки `.sql` нужно запустить `make dashboard` и закоммитить оба файла. Проверка, что JSON собран из
текущих `.sql`: `make dashboard && git diff --exit-code configs/grafana/dashboards/energosbyt.json`.

## Airflow: витрина собираемости

DAG [dags/energosbyt_billing.py](dags/energosbyt_billing.py) запускается 11-го числа в 03:00 по Москве, когда срок
оплаты счетов за прошлый месяц (10-е число) уже прошёл. Один прогон собирает один месяц.

```text
refresh_billing_month ──► validate_billing ──► pick_path ──► quarantine ─┐
                                                  │                      ├─► summary
                                                  └──────────► publish ──┘
```

| Задача | Что делает |
| --- | --- |
| `refresh_billing_month` | `DROP PARTITION` месяца, затем `INSERT` в `mart_billing_dist` из счетов, платежей и адресов |
| `validate_billing` | сверяет с `fact_invoice` число строк и `sum(charged)`, расхождение валит задачу; сирот только считает |
| `pick_path` | `quarantine`, если есть сироты, иначе `publish` |
| `quarantine` | заменяет в `bad_payments` партицию месяца текущими сиротами |
| `publish` | печатает, что витрина месяца опубликована |
| `summary` | печатает месяц, начислено, собрано и число сирот |

- **Месяц** это начало месяца от `data_interval_start`. Airflow 3 по умолчанию даёт cron-расписанию пустое окно,
  и ручной запуск с датой 2023-12-15 собрал бы декабрь. Поэтому в `docker-compose.yml` включён
  `AIRFLOW__SCHEDULER__CREATE_CRON_DATA_INTERVALS`.
- **Сирота** это платёж, для которого нет счёта с той же парой (`realty_id`, `invoice_deadline`). В витрину он
  не попадает. Это плохие входные данные, а не ошибка кода, поэтому прогон остаётся зелёным.
- **Платежи суммируются до джойна** со счетами: иначе несколько частичных оплат размножили бы строку счёта
  и завысили `charged`.
- **`billing_month` берётся из окна прогона**, а не из строк: ошибка в фильтре не запишет данные в чужие партиции,
  и её поймает `validate_billing`.
- **Вставка ждёт обе реплики** (`insert_quorum = 2`): следующая задача может читать с любой из них.
- **Реквизиты ClickHouse** лежат в connection `energosbyt_ch`. Он импортируется при старте контейнера из
  `configs/airflow/connections.json.tmpl`, значения подставляются из `.env.local`.

Новый DAG стоит на паузе, её нужно снять в UI после `make setup`: до него таблиц ещё нет. После снятия паузы
Airflow сразу запускает последний закрытый месяц. Если счетов за него в датасете нет, прогон зелёный и пустой.

### Сценарии

Данные: 36 000 счетов и 40 606 платежей, то есть после `make setup` и полного прогона `make streamer-start`.

| Сценарий | Что запускали | Airflow | ClickHouse |
| --- | --- | --- | --- |
| Первый прогон | Trigger, логическая дата 2023-12-15 | зелёный, `publish` выполнена, `quarantine` пропущена | партиция `202311`, 1 000 строк на 1 000 счетов |
| Бэкфилл | Trigger 2024-01-15 и 2024-02-15 | два зелёных прогона | добавились `202312` и `202401` по 1 000 строк, ноябрь не изменился |
| Идемпотентность | Clear ноябрьского прогона | тот же прогон, вторая попытка, зелёный | строки и суммы те же, дублей нет |
| Сирота в карантине | `make demo-orphan`, Clear ноября | зелёный, `quarantine` выполнена, `publish` пропущена | платёж объекта 999999 в `bad_payments`, витрина не изменилась; повторный Clear не дублирует его |
| Сирота убрана | `make demo-fix`, Clear ноября | зелёный, снова `publish` | платежа нет в `fact_payments`, запись в `bad_payments` остаётся как история |
| Баг пайплайна | из подзапроса счетов убран `WHERE` с месяцем | `validate_billing` красная после 3 попыток, следующие задачи `upstream_failed` | начислено в витрине 5 468 963 260, в счетах 135 763 160; после исправления и нового прогона суммы вернулись |

Собранные месяцы, в копейках:

| `billing_month` | Строк | `charged` | `paid` | `debt` | Объектов с переплатой |
| --- | --- | --- | --- | --- | --- |
| 2023-11-01 | 1 000 | 135 763 160 | 117 799 454 | 17 963 706 | 58 |
| 2023-12-01 | 1 000 | 140 941 840 | 123 110 627 | 17 831 213 | 48 |
| 2024-01-01 | 1 000 | 141 200 020 | 121 147 777 | 20 052 243 | 51 |

Запросы для проверки:

```sql
SELECT billing_month, count(), sum(charged), sum(paid), sum(debt), countIf(debt < 0)
FROM energosbyt.mart_billing_dist GROUP BY billing_month ORDER BY billing_month;

SELECT * FROM energosbyt.bad_payments_dist;
```

Второй Trigger с той же логической датой вернёт 409, поэтому месяц повторяют через Clear. `make teardown` чистит
кластер, но не историю Airflow: после нового `make setup` месяцы тоже пересобирают через Clear.

## Данные

| Таблица | Строк | Содержимое |
| --- | --- | --- |
| `dim_realty` | 1 000 | 5 домов, 950 квартир и 50 нежилых помещений |
| `dim_users` | 1 000 | `user_id = realty_id`, у ~10% заполнен `phone_prev` |
| `dim_tariffs` | 3 | тариф 1: с 2023-01-01, 2024-07-01, 2025-11-01 (открыта до 2099-01-01) |
| `dim_gauges` | 1 050 | счётчик `id = realty_id`, 50 замен с id 1001..1050 |
| `fact_gauge_bindings` | 1 100 в CSV, 1 000 в таблице | `+1 v1` на каждый объект, замены добавляют `-1 v1` и `+1 v2` |
| `fact_invoice` | 36 000 | ежемесячные, выставлены в последний день месяца в 23:59:59 по версии тарифа на этот момент |
| `fact_meter_readings` | 1 128 993 сообщения, 1 096 000 в таблице | из Kafka: ежедневные нарастающие показания 2023-11-01..2026-10-31, ~3% с корректировкой |
| `fact_payments` | 40 606 | из Kafka: платежи по счетам, собираемость 86.8% |

Строк в `fact_gauge_bindings` меньше, чем в CSV, из-за настройки `optimize_on_insert` (включена по умолчанию):
строки внутри одного `INSERT` схлопываются уже при записи. Пары `+1`/`-1` попадают в один блок вставки и
до таблицы не доходят. Через API каждая строка пишется отдельным `INSERT`, поэтому в сценариях SCD видны обе
строки до слияния.

## Сценарии и запросы для отладки

- [docs/lab2-scenarios.md](docs/lab2-scenarios.md): сценарии лабы 2 (шард контрольного сообщения, репликация,
  корректировка из потока, API на кластере, отказ второй реплики, собираемость, 36 месяцев) и запросы
  самопроверки с результатами.
- [docs/scd-scenarios.md](docs/scd-scenarios.md): SQL и запросы к API для каждого сценария SCD лабы 1.
- [api/energosbyt.http](api/energosbyt.http): запросы ко всем эндпоинтам, включая ошибки 400 и 404.
  Запускается из IntelliJ IDEA (HTTP Client) или VS Code (расширение REST Client).
