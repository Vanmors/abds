SELECT formatDateTime(c.month, '%Y-%m') AS month, c.charged AS `Начислено`, p.paid AS `Оплачено`
FROM
(
    SELECT toStartOfMonth(subtractMonths(deadline, 1)) AS month, sum(price) / 100 AS charged
    FROM energosbyt.fact_invoice_dist
    GROUP BY month
) AS c
LEFT JOIN
(
    SELECT toStartOfMonth(subtractMonths(invoice_deadline, 1)) AS month, sum(price) / 100 AS paid
    FROM energosbyt.fact_payments_dist
    GROUP BY month
) AS p USING month
ORDER BY c.month
