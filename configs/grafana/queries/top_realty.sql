WITH
    (SELECT toStartOfMonth(max(reading_date)) FROM energosbyt.fact_meter_readings_dist) AS last_month,
    monthly AS
    (
        SELECT realty_id, gauge_id, toStartOfMonth(reading_date) AS month,
               toInt64(min(day_kw + night_kw)) AS month_first,
               toInt64(max(day_kw + night_kw)) AS month_last
        FROM energosbyt.fact_meter_readings_dist FINAL
        WHERE reading_date >= subtractMonths(last_month, 1)
        GROUP BY realty_id, gauge_id, month
    ),
    consumption AS
    (
        SELECT realty_id, sum(kwh) AS kwh
        FROM
        (
            SELECT realty_id, month, month_last - lagInFrame(month_last, 1, month_first) OVER w AS kwh
            FROM monthly
            WINDOW w AS (PARTITION BY realty_id, gauge_id ORDER BY month ROWS BETWEEN 1 PRECEDING AND CURRENT ROW)
        )
        WHERE month = last_month
        GROUP BY realty_id
    )
SELECT concat('#', toString(c.realty_id), ' ', r.address, if(r.number = '', '', concat(', кв. ', r.number))) AS realty, c.kwh AS kwh
FROM consumption AS c
INNER JOIN energosbyt.dim_realty_dist AS r ON r.id = c.realty_id
ORDER BY kwh DESC
LIMIT 10
