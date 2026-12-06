SELECT concat('шард ', toString(_shard_num)) AS shard, count() AS `Показания`
FROM energosbyt.fact_meter_readings_dist
GROUP BY _shard_num
ORDER BY _shard_num
