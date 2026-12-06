package com.vanmors.abds.streamer;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.PropertyNamingStrategies;
import com.vanmors.abds.streamer.message.PaymentMessage;
import com.vanmors.abds.streamer.message.ReadingMessage;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.format.DateTimeFormatter;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public final class Streamer {

    private static final String READINGS_FILE = "fact_meter_readings.csv";
    private static final String INVOICES_FILE = "fact_invoice.csv";
    private static final DateTimeFormatter DATE_TIME_FORMAT = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    private static final double UNPAID_SHARE = 0.10;
    private static final double PARTIAL_SHARE = 0.15;
    private static final double OVERPAID_SHARE = 0.05;
    private static final int MAX_PARTIAL_PAYMENTS = 3;
    private static final int MAX_DAYS_AFTER_DEADLINE = 20;

    // 1126 days (readings and late payments) take about 6 minutes, the task limit is 10.
    private static final long DAY_DURATION_MS = 300;
    private static final long STOP_TIMEOUT_SECONDS = 5;

    private static final Logger LOG = LoggerFactory.getLogger(Streamer.class);
    private static final ObjectMapper MAPPER = new ObjectMapper()
            .setPropertyNamingStrategy(PropertyNamingStrategies.SNAKE_CASE);

    private final StreamerConfig config;
    private final KafkaProducer<String, String> producer;
    private final CountDownLatch finished = new CountDownLatch(1);
    private volatile boolean stopped;

    public Streamer(final StreamerConfig config, final KafkaProducer<String, String> producer) {
        this.config = config;
        this.producer = producer;
    }

    public void run() {
        try {
            final Map<LocalDate, List<ReadingMessage>> readings = loadReadings();
            final Map<LocalDate, List<PaymentMessage>> payments = generatePayments(loadInvoices());
            final var days = new TreeSet<>(readings.keySet());
            days.addAll(payments.keySet());
            LOG.info("Streaming {} days", days.size());

            for (final LocalDate day : days) {
                if (stopped) {
                    LOG.info("Stopped before {}", day);
                    break;
                }
                final long startedAt = System.currentTimeMillis();
                for (final ReadingMessage reading : readings.getOrDefault(day, List.of())) {
                    send(Topics.gauges(reading.realtyId()), reading);
                }
                for (final PaymentMessage payment : payments.getOrDefault(day, List.of())) {
                    send(Topics.payments(payment.realtyId()), payment);
                }
                if (day.getDayOfMonth() == 1) {
                    LOG.info("Sent {}", day);
                }
                pace(startedAt);
            }
            producer.flush();
            LOG.info("Done");
        } finally {
            finished.countDown();
        }
    }

    private void send(final String topic, final Object message) {
        producer.send(new ProducerRecord<>(topic, toJson(message)), (metadata, e) -> {
            if (e != null) {
                LOG.error("Failed to send to {}", topic, e);
            }
        });
    }

    private static String toJson(final Object message) {
        try {
            return MAPPER.writeValueAsString(message);
        } catch (final JsonProcessingException e) {
            throw new IllegalStateException(e);
        }
    }

    private static void pace(final long dayStartedAt) {
        final long left = DAY_DURATION_MS - (System.currentTimeMillis() - dayStartedAt);
        if (left <= 0) {
            return;
        }
        try {
            Thread.sleep(left);
        } catch (final InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private Map<LocalDate, List<ReadingMessage>> loadReadings() {
        final var readingsToDate = new TreeMap<LocalDate, List<ReadingMessage>>();
        try (final BufferedReader reader = Files.newBufferedReader(config.dataDir().resolve(READINGS_FILE))) {
            String line;
            reader.readLine();
            while ((line = reader.readLine()) != null) {
                final var reading = line.split(",");
                final var readingsMessage = new ReadingMessage(Long.parseLong(reading[0]), Long.parseLong(reading[1]),
                        Long.parseLong(reading[2]), Long.parseLong(reading[3]), reading[4], Long.parseLong(reading[5]),
                        Long.parseLong(reading[6]), reading[7]);
                readingsToDate.computeIfAbsent(LocalDate.parse(reading[4]), date -> new ArrayList<>())
                        .add(readingsMessage);
            }
        } catch (final IOException e) {
            throw new UncheckedIOException(e);
        }
        return readingsToDate;
    }

    private List<Invoice> loadInvoices() {
        final var invoices = new ArrayList<Invoice>();
        try (final BufferedReader reader = Files.newBufferedReader(config.dataDir().resolve(INVOICES_FILE))) {
            String line;
            reader.readLine();
            while ((line = reader.readLine()) != null) {
                final var invoice = line.split(",");
                invoices.add(new Invoice(Long.parseLong(invoice[0]), Long.parseLong(invoice[1]),
                        Long.parseLong(invoice[6]), LocalDate.parse(invoice[7]),
                        LocalDateTime.parse(invoice[8], DATE_TIME_FORMAT)));
            }
        } catch (final IOException e) {
            throw new UncheckedIOException(e);
        }
        return invoices;
    }

    private static Map<LocalDate, List<PaymentMessage>> generatePayments(final List<Invoice> invoices) {
        final var paymentsToDate = new TreeMap<LocalDate, List<PaymentMessage>>();
        final var random = new Random(42);
        for (Invoice invoice : invoices) {
            for (PaymentMessage payment : paymentsFor(random, invoice)) {
                final var paidOn = LocalDate.parse(payment.createdAt(), DATE_TIME_FORMAT);
                paymentsToDate.computeIfAbsent(paidOn, date -> new ArrayList<>()).add(payment);
            }
        }
        return paymentsToDate;
    }

    private static List<PaymentMessage> paymentsFor(final Random random, final Invoice invoice) {
        final long realtyId = invoice.realtyId();
        final long userId = invoice.userId();
        final long price = invoice.price();
        final LocalDate deadline = invoice.deadline();
        final LocalDateTime issuedAt = invoice.issuedAt();
        final double kind = random.nextDouble();
        if (kind < UNPAID_SHARE) {
            return List.of();
        }
        if (kind < UNPAID_SHARE + PARTIAL_SHARE) {
            final int count = 2 + random.nextInt(MAX_PARTIAL_PAYMENTS - 1);
            final long total = Math.max(count, price * (50 + random.nextInt(50)) / 100);
            final var paidAt = new ArrayList<LocalDateTime>();
            for (int i = 0; i < count; i++) {
                paidAt.add(randomMoment(random, issuedAt, deadline.plusDays(MAX_DAYS_AFTER_DEADLINE)));
            }
            paidAt.sort(null);
            final var payments = new ArrayList<PaymentMessage>();
            long remaining = total;
            for (int i = 0; i < count; i++) {
                final int left = count - i - 1;
                final long part = left == 0 ? remaining
                        : Math.max(1, Math.min(remaining - left, remaining * (30 + random.nextInt(31)) / 100));
                remaining -= part;
                payments.add(payment(realtyId, userId, part, deadline, paidAt.get(i)));
            }
            return payments;
        }
        final long amount = kind < UNPAID_SHARE + PARTIAL_SHARE + OVERPAID_SHARE
                ? price + price * (1 + random.nextInt(10)) / 100
                : price;
        return List.of(payment(realtyId, userId, amount, deadline, randomMoment(random, issuedAt, deadline)));
    }

    private static PaymentMessage payment(final long realtyId, final long userId, final long price,
                                          final LocalDate deadline, final LocalDateTime paidAt) {
        return new PaymentMessage(realtyId, userId, price, deadline.toString(), paidAt.format(DATE_TIME_FORMAT));
    }

    private static LocalDateTime randomMoment(final Random random, final LocalDateTime issuedAt,
                                              final LocalDate lastDay) {
        final LocalDate firstDay = issuedAt.toLocalDate().plusDays(1);
        final long days = ChronoUnit.DAYS.between(firstDay, lastDay) + 1;
        final LocalDate day = firstDay.plusDays(random.nextLong(days));
        return LocalDateTime.of(day, LocalTime.of(8 + random.nextInt(14), random.nextInt(60), random.nextInt(60)));
    }

    // Called from the shutdown hook: the JVM exits once hooks finish, so wait for run() to flush the producer.
    public void stop() {
        stopped = true;
        try {
            finished.await(STOP_TIMEOUT_SECONDS, TimeUnit.SECONDS);
        } catch (final InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private record Invoice(long realtyId, long userId, long price, LocalDate deadline, LocalDateTime issuedAt) {
    }
}
