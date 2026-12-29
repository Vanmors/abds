package com.vanmors.abds.model;

public record Payment(long price, String invoice_deadline, String created_at) {
}
