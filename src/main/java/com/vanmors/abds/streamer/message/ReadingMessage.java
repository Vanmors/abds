package com.vanmors.abds.streamer.message;

public record ReadingMessage(long realtyId, long userId, long tariffId, long gaugeId, String readingDate,
                             long dayKw, long nightKw, String createdAt) {
}
