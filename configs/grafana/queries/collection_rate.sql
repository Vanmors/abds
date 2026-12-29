SELECT round(100 * (SELECT sum(price) FROM energosbyt.fact_payments_dist)
                 / (SELECT sum(price) FROM energosbyt.fact_invoice_dist), 1) AS collection_rate
