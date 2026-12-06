package com.vanmors.abds.model;

import java.util.List;

public record PaymentList(List<Payment> payments, long count) {
}
