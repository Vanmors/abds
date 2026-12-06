package com.vanmors.abds.repository;

import com.clickhouse.client.api.Client;
import com.vanmors.abds.model.Payment;

import java.util.List;
import java.util.Map;

public class PaymentRepository {

    // Extra sort columns keep pagination stable when several payments share created_at.
    private static final String FIND_BY_REALTY_ID = """
            SELECT price, toString(invoice_deadline) AS invoice_deadline_text, toString(created_at) AS created_at_text
            FROM fact_payments_dist
            WHERE realty_id = {realty_id:UInt64}
            ORDER BY created_at DESC, invoice_deadline DESC, price DESC
            LIMIT {limit:UInt64} OFFSET {offset:UInt64}
            """;

    private static final String COUNT_BY_REALTY_ID = """
            SELECT count() AS total
            FROM fact_payments_dist
            WHERE realty_id = {realty_id:UInt64}
            """;

    private final Client client;

    public PaymentRepository(final Client client) {
        this.client = client;
    }

    public List<Payment> findPage(final long realtyId, final long limit, final long offset) {
        return client.queryAll(FIND_BY_REALTY_ID, Map.of("realty_id", realtyId, "limit", limit, "offset", offset))
                .stream()
                .map(row -> new Payment(
                        row.getLong("price"),
                        row.getString("invoice_deadline_text"),
                        row.getString("created_at_text")))
                .toList();
    }

    public long countByRealty(final long realtyId) {
        return client.queryAll(COUNT_BY_REALTY_ID, Map.of("realty_id", realtyId)).getFirst().getLong("total");
    }
}
