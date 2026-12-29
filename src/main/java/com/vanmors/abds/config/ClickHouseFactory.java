package com.vanmors.abds.config;

import com.clickhouse.client.api.Client;

public final class ClickHouseFactory {

    private ClickHouseFactory() {
    }

    public static Client create(AppConfig config) {
        return new Client.Builder()
                .addEndpoint("http://" + config.clickhouseHost() + ":" + config.clickhouseHttpPort())
                .setUsername(config.clickhouseUser())
                .setPassword(config.clickhousePassword())
                .setDefaultDatabase(config.clickhouseDatabase())
                // Inserts into *_dist return only after the rows reach the shards, so a read right after a write sees them.
                .serverSetting("distributed_foreground_insert", "1")
                .build();
    }
}
