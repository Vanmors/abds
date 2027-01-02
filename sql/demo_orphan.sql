-- A November 2023 payment of a realty that does not exist, so it has no invoice.
-- Deduplication is off: after demo_fix.sql the same block would be dropped as already inserted.
INSERT INTO energosbyt.fact_payments_dist (realty_id, user_id, price, invoice_deadline, created_at)
SETTINGS distributed_foreground_insert = 1, insert_quorum = 2, deduplicate_insert = 'disable'
VALUES (999999, 1, 50000, '2023-12-10', '2023-12-05 12:00:00');
