package com.vanmors.abds.streamer;

import org.apache.kafka.clients.producer.KafkaProducer;

public class StreamerMain {
    public static void main(String[] args) {
        final StreamerConfig config = StreamerConfig.fromEnv();
        try (KafkaProducer<String, String> producer = KafkaProducerFactory.create(config)) {
            final Streamer streamer = new Streamer(config, producer);
            Runtime.getRuntime().addShutdownHook(new Thread(streamer::stop));
            streamer.run();
        }
    }
}
