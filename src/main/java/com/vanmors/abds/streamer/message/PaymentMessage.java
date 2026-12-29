package com.vanmors.abds.streamer.message;

public record PaymentMessage(long realtyId, long userId, long price, String invoiceDeadline, String createdAt) {
}
