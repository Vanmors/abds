"""Monthly payment collection mart: what was charged, what was paid and who owes.

A run rebuilds one partition of mart_billing, the month of its data_interval_start,
and moves payments without an invoice to bad_payments.
"""

from contextlib import closing
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

import clickhouse_connect
from airflow.exceptions import AirflowException
from airflow.sdk import dag, get_current_context, task
from airflow.sdk.bases.hook import BaseHook

CONN_ID = "energosbyt_ch"
TIMEZONE = ZoneInfo("Europe/Moscow")

# An invoice for month M is due on the 10th of M+1. Payments refer to the same deadline.
INVOICE_IN_MONTH = "toStartOfMonth(dateSub(MONTH, 1, deadline)) = {month:Date}"
PAYMENT_IN_MONTH = "toStartOfMonth(dateSub(MONTH, 1, invoice_deadline)) = {month:Date}"

# Payments are summed before the join: several payments of one invoice would multiply its charge.
# billing_month is the run month, not a value computed from the row, so a wrong filter cannot
# spill rows into other partitions and is caught by validate_billing.
INSERT_MART = f"""
INSERT INTO energosbyt.mart_billing_dist (billing_month, realty_id, address, charged, paid, debt)
SELECT
    {{month:Date}},
    i.realty_id,
    any(r.address),
    sum(i.charged) AS total_charged,
    sum(p.paid) AS total_paid,
    toInt64(total_charged) - toInt64(total_paid)
FROM
(
    SELECT realty_id, deadline, sum(price) AS charged
    FROM energosbyt.fact_invoice_dist
    WHERE {INVOICE_IN_MONTH}
    GROUP BY realty_id, deadline
) AS i
LEFT JOIN
(
    SELECT realty_id, invoice_deadline, sum(price) AS paid
    FROM energosbyt.fact_payments_dist
    WHERE {PAYMENT_IN_MONTH}
    GROUP BY realty_id, invoice_deadline
) AS p ON p.realty_id = i.realty_id AND p.invoice_deadline = i.deadline
LEFT ANY JOIN energosbyt.dim_realty_dist AS r ON r.id = i.realty_id
GROUP BY i.realty_id
"""

ORPHAN_PAYMENTS = f"""
FROM energosbyt.fact_payments_dist
WHERE {PAYMENT_IN_MONTH}
  AND (realty_id, invoice_deadline) GLOBAL NOT IN
  (
      SELECT realty_id, deadline
      FROM energosbyt.fact_invoice_dist
      WHERE {INVOICE_IN_MONTH}
  )
"""

INSERT_QUARANTINE = f"""
INSERT INTO energosbyt.bad_payments_dist
    (realty_id, user_id, price, invoice_deadline, created_at, quarantined_at)
SELECT realty_id, user_id, price, invoice_deadline, created_at, now()
{ORPHAN_PAYMENTS}
"""


def ch_client():
    conn = BaseHook.get_connection(CONN_ID)
    if conn.host is None or conn.port is None:
        raise AirflowException(f"connection {CONN_ID} is incomplete: host={conn.host}, port={conn.port}")
    return closing(
        clickhouse_connect.get_client(
            host=conn.host,
            port=conn.port,
            username=conn.login or "default",
            password=conn.password or "",
            settings={
                "distributed_foreground_insert": 1,
                "insert_quorum": 2,
                "deduplicate_insert": "disable",
            },
        )
    )


def billing_month() -> date:
    start = get_current_context()["data_interval_start"]
    return start.astimezone(TIMEZONE).date().replace(day=1)


def drop_month(client, table: str, month: date) -> None:
    client.command(f"ALTER TABLE energosbyt.{table} ON CLUSTER energosbyt DROP PARTITION {month:%Y%m}")


def rubles(kopecks: int) -> str:
    return f"{kopecks / 100:,.2f} руб."


@dag(
    dag_id="energosbyt_billing",
    description="Ежемесячная витрина собираемости платежей «ЭнергоСбыта»",
    schedule="0 3 11 * *",
    start_date=datetime(2023, 11, 1, tzinfo=TIMEZONE),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 2, "retry_delay": timedelta(seconds=15)},
)
def energosbyt_billing():
    @task
    def refresh_billing_month() -> None:
        month = billing_month()
        with ch_client() as client:
            drop_month(client, "mart_billing", month)
            client.command(INSERT_MART, parameters={"month": month})
        print(f"витрина месяца {month:%Y-%m} пересобрана")

    @task
    def validate_billing() -> dict:
        """Fails on a pipeline bug. Orphan payments are bad input, not a bug: they are only counted."""
        month = billing_month()
        parameters = {"month": month}
        with ch_client() as client:
            mart_rows, mart_charged, mart_paid = client.query(
                "SELECT count(), sum(charged), sum(paid) FROM energosbyt.mart_billing_dist "
                "WHERE billing_month = {month:Date}",
                parameters=parameters,
            ).first_row
            invoice_rows, invoice_charged = client.query(
                f"SELECT count(), sum(price) FROM energosbyt.fact_invoice_dist WHERE {INVOICE_IN_MONTH}",
                parameters=parameters,
            ).first_row
            orphans = client.query(f"SELECT count() {ORPHAN_PAYMENTS}", parameters=parameters).first_row[0]

        counters = (
            f"строк в витрине {mart_rows}, счетов {invoice_rows}; "
            f"начислено в витрине {mart_charged}, в счетах {invoice_charged}; платежей-сирот {orphans}"
        )
        print(f"{month:%Y-%m}: {counters}")
        if mart_rows != invoice_rows or mart_charged != invoice_charged:
            raise AirflowException(f"витрина месяца {month:%Y-%m} не сходится с фактом: {counters}")
        return {"month": f"{month:%Y-%m}", "charged": mart_charged, "paid": mart_paid, "orphans": orphans}

    @task.branch
    def pick_path(report: dict) -> str:
        return "quarantine" if report["orphans"] > 0 else "publish"

    # Both branches read the report from XCom by task id: passing it as an argument
    # would add edges that bypass pick_path.
    @task
    def quarantine() -> dict:
        month = billing_month()
        with ch_client() as client:
            drop_month(client, "bad_payments", month)
            client.command(INSERT_QUARANTINE, parameters={"month": month})
        report = get_current_context()["ti"].xcom_pull(task_ids="validate_billing")
        print(f"платежей-сирот месяца {report['month']} в карантине: {report['orphans']}")
        return report

    @task
    def publish() -> dict:
        report = get_current_context()["ti"].xcom_pull(task_ids="validate_billing")
        print(f"витрина месяца {report['month']} опубликована")
        return report

    # Without the trigger rule summary would be skipped together with the branch that was not taken.
    @task(trigger_rule="none_failed_min_one_success")
    def summary(quarantined: dict | None, published: dict | None) -> None:
        report = quarantined or published
        print(f"Собираемость за {report['month']}")
        print(f"  начислено:      {rubles(report['charged'])}")
        print(f"  собрано:        {rubles(report['paid'])}")
        print(f"  платежей-сирот: {report['orphans']}")

    refreshed = refresh_billing_month()
    report = validate_billing()
    path = pick_path(report)
    quarantined = quarantine()
    published = publish()

    refreshed >> report
    path >> [quarantined, published]
    summary(quarantined, published)


energosbyt_billing()
