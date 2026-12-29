SELECT (SELECT count() FROM energosbyt.fact_meter_readings_dist) AS `Показаний`,
       (SELECT count() FROM energosbyt.fact_payments_dist) AS `Платежей`
