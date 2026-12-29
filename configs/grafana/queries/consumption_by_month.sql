WITH monthly AS
(
    SELECT realty_id, gauge_id, toStartOfMonth(reading_date) AS month,
           toInt64(min(day_kw + night_kw)) AS month_first,
           toInt64(max(day_kw + night_kw)) AS month_last
    FROM energosbyt.fact_meter_readings_dist FINAL
    GROUP BY realty_id, gauge_id, month
)
SELECT formatDateTime(month, '%Y-%m') AS month, sum(kwh) AS `кВт·ч`
FROM
(
    SELECT month, month_last - lagInFrame(month_last, 1, month_first) OVER w AS kwh
    FROM monthly
    WINDOW w AS (PARTITION BY realty_id, gauge_id ORDER BY month ROWS BETWEEN 1 PRECEDING AND CURRENT ROW)
)
GROUP BY month
ORDER BY month
