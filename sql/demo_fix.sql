-- mutations_sync = 2 waits for both replicas, so the next DAG run does not see the payment.
ALTER TABLE energosbyt.fact_payments ON CLUSTER energosbyt
DELETE WHERE realty_id = 999999 AND invoice_deadline = '2023-12-10'
SETTINGS mutations_sync = 2;
