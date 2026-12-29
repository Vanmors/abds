-- Views go first: the consumer group cannot be deleted while a Kafka table still reads it.
DROP VIEW IF EXISTS energosbyt.mv_kafka_to_meter_readings_shard__SHARD__ SYNC;
DROP VIEW IF EXISTS energosbyt.mv_kafka_to_payments_shard__SHARD__ SYNC;
DROP TABLE IF EXISTS energosbyt.kafka_gauge_readings_shard__SHARD__ SYNC;
DROP TABLE IF EXISTS energosbyt.kafka_payments_shard__SHARD__ SYNC;
