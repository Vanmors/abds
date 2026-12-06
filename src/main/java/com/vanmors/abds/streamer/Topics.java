package com.vanmors.abds.streamer;

public final class Topics {

    private static final int SHARDS = 3;

    private Topics() {
    }

    public static String gauges(final long realtyId) {
        return "gauges_shard" + shard(realtyId);
    }

    public static String payments(final long realtyId) {
        return "payments_shard" + shard(realtyId);
    }

    private static long shard(final long realtyId) {
        return (realtyId - 1) % SHARDS + 1;
    }
}
