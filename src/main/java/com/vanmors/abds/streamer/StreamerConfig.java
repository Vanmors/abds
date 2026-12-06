package com.vanmors.abds.streamer;

import java.nio.file.Path;

public record StreamerConfig(String kafkaBootstrapServers, Path dataDir) {

    public static StreamerConfig fromEnv() {
        return new StreamerConfig(
                required("KAFKA_BOOTSTRAP_SERVERS"),
                Path.of(required("DATA_DIR")));
    }

    private static String required(String name) {
        String value = System.getenv(name);
        if (value == null || value.isBlank()) {
            throw new IllegalStateException(name + " is not set");
        }
        return value;
    }
}
