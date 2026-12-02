#include <ghostty/vt.h>

#include <err.h>
#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

enum {
    columns = 120,
    rows = 40,
    parse_lines = 512,
    snapshot_lines = 8192,
    write_chunk = 4096,
    parse_samples = 500,
    snapshot_samples = 300,
    socket_samples = 4000,
    terminal_warmups = 20,
    socket_warmups = 200,
    socket_bytes = 64,
};

static const size_t continuation_limit = 1024 * 1024;
static const size_t scrollback_limit = 10 * 1024 * 1024;

static void check(GhosttyResult result, const char *operation) {
    if (result != GHOSTTY_SUCCESS)
        errx(1, "%s failed (engine result %d)", operation, (int)result);
}

static size_t make_fixture(char *output, size_t capacity, size_t lines) {
    size_t used = 0;
    for (size_t i = 0; i < lines; i++) {
        int length = snprintf(output + used, capacity - used,
            "\x1b[3%zum[%05zu]\x1b[0m job %04zu compiling α-stage │ synthetic output %08zu\r\n",
            i % 8, i, i % 1024, i * 37);
        if (length < 0 || (size_t)length >= capacity - used)
            errx(1, "fixture buffer too small");
        used += (size_t)length;
    }
    return used;
}

static GhosttyTerminal new_terminal(void) {
    GhosttyTerminal terminal = NULL;
    check(ghostty_terminal_new(NULL, &terminal, columns, rows), "create terminal");
    check(ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,
        &scrollback_limit), "set scrollback limit");
    check(ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES,
        &continuation_limit), "enable parser continuation");
    return terminal;
}

static size_t history_rows(GhosttyTerminal terminal) {
    size_t count = 0;
    check(ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS,
        &count), "read history row count");
    return count;
}

static void feed(GhosttyTerminal terminal, const char *input, size_t length) {
    for (size_t offset = 0; offset < length;) {
        size_t remaining = length - offset;
        size_t chunk = remaining < write_chunk ? remaining : write_chunk;
        ghostty_terminal_vt_write(terminal, (const uint8_t *)input + offset, chunk);
        offset += chunk;
    }
}

static uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static void measure_parse(const char *input, size_t length, uint64_t *latency) {
    for (int i = -terminal_warmups; i < parse_samples; i++) {
        GhosttyTerminal terminal = new_terminal();
        uint64_t start = now_ns();
        feed(terminal, input, length);
        uint64_t elapsed = now_ns() - start;
        if (history_rows(terminal) != parse_lines + 1 - rows)
            errx(1, "unexpected parse history row count");
        ghostty_terminal_free(terminal);
        if (i >= 0)
            latency[i] = elapsed;
    }
}

struct snapshot_info {
    size_t bytes;
    size_t history_rows;
};

static struct snapshot_info measure_snapshot(const char *input, size_t length,
        uint64_t *encode_latency, uint64_t *decode_latency) {
    GhosttyTerminal terminal = new_terminal();
    feed(terminal, input, length);
    size_t history = history_rows(terminal);
    if (history == 0)
        errx(1, "snapshot fixture has empty history");

    size_t capacity = 0;
    if (ghostty_snapshot_encode_buf(terminal, NULL, 0, &capacity) != GHOSTTY_OUT_OF_SPACE ||
            capacity == 0)
        errx(1, "could not size snapshot buffer");
    uint8_t *snapshot = malloc(capacity);
    if (!snapshot)
        err(1, "allocate snapshot buffer");
    size_t written = 0;

    for (int i = -terminal_warmups; i < snapshot_samples; i++) {
        uint64_t start = now_ns();
        GhosttyResult result = ghostty_snapshot_encode_buf(terminal, snapshot, capacity, &written);
        uint64_t elapsed = now_ns() - start;
        check(result, "encode snapshot");
        if (i >= 0)
            encode_latency[i] = elapsed;
    }
    ghostty_terminal_free(terminal);

    const bool retain_continuation = true;
    for (int i = -terminal_warmups; i < snapshot_samples; i++) {
        GhosttySnapshotDecoder decoder = NULL;
        GhosttyTerminal restored = NULL;
        uint64_t start = now_ns();
        check(ghostty_snapshot_decoder_new_buf(NULL, &decoder, snapshot, written), "create decoder");
        check(ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_MAX_CONTINUATION_BYTES,
            &continuation_limit), "set decoder continuation limit");
        check(ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION,
            &retain_continuation), "retain decoder continuation");
        GhosttyResult result = ghostty_snapshot_decoder_decode(decoder, &restored);
        uint64_t elapsed = now_ns() - start;
        check(result, "decode snapshot through FINISH");
        size_t consumed = 0;
        check(ghostty_snapshot_decoder_get(decoder, GHOSTTY_SNAPSHOT_DECODER_DATA_SOURCE_OFFSET,
            &consumed), "read snapshot offset");
        if (consumed != written || history_rows(restored) != history)
            errx(1, "snapshot round trip lost data");
        ghostty_snapshot_decoder_free(decoder);
        ghostty_terminal_free(restored);
        if (i >= 0)
            decode_latency[i] = elapsed;
    }

    free(snapshot);
    return (struct snapshot_info){ .bytes = written, .history_rows = history };
}

static void transfer(int fd, void *buffer, size_t length, bool send) {
    uint8_t *bytes = buffer;
    while (length > 0) {
        ssize_t count = send ? write(fd, bytes, length) : read(fd, bytes, length);
        if (count < 0) {
            if (errno == EINTR)
                continue;
            err(1, "%s socket payload", send ? "write" : "read");
        }
        if (count == 0)
            errx(1, "socket closed during transfer");
        bytes += count;
        length -= (size_t)count;
    }
}

static void *echo_requests(void *context) {
    int fd = *(int *)context;
    uint8_t request[socket_bytes];
    for (int i = 0; i < socket_samples + socket_warmups; i++) {
        transfer(fd, request, sizeof(request), false);
        transfer(fd, request, sizeof(request), true);
    }
    return NULL;
}

struct socket_info {
    int send_buffer;
    int receive_buffer;
};

static int socket_buffer(int fd, int option) {
    int size = 0;
    socklen_t length = sizeof(size);
    if (getsockopt(fd, SOL_SOCKET, option, &size, &length) != 0)
        err(1, "read socket buffer size");
    return size;
}

static struct socket_info measure_socket(uint64_t *latency) {
    int endpoints[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, endpoints) != 0)
        err(1, "create Unix socket pair");
    struct socket_info info = {
        .send_buffer = socket_buffer(endpoints[0], SO_SNDBUF),
        .receive_buffer = socket_buffer(endpoints[0], SO_RCVBUF),
    };
    const struct timeval timeout = { .tv_sec = 5 };
    const int no_sigpipe = 1;
    for (size_t i = 0; i < 2; i++) {
        if (setsockopt(endpoints[i], SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe)) ||
            setsockopt(endpoints[i], SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) ||
            setsockopt(endpoints[i], SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)))
            err(1, "configure Unix socket");
    }

    pthread_t echo;
    int result = pthread_create(&echo, NULL, echo_requests, &endpoints[1]);
    if (result != 0)
        errx(1, "start socket echo: %s", strerror(result));

    uint64_t request[socket_bytes / sizeof(uint64_t)] = {0};
    uint8_t reply[socket_bytes];
    for (int i = -socket_warmups; i < socket_samples; i++) {
        request[0] = (uint64_t)(i + socket_warmups);
        uint64_t start = now_ns();
        transfer(endpoints[0], request, sizeof(request), true);
        transfer(endpoints[0], reply, sizeof(reply), false);
        uint64_t elapsed = now_ns() - start;
        if (memcmp(request, reply, sizeof(reply)) != 0)
            errx(1, "socket reply did not match request");
        if (i >= 0)
            latency[i] = elapsed;
    }

    result = pthread_join(echo, NULL);
    if (result != 0)
        errx(1, "join socket echo: %s", strerror(result));
    close(endpoints[0]);
    close(endpoints[1]);
    return info;
}

static int compare_latency(const void *a, const void *b) {
    uint64_t lhs = *(const uint64_t *)a;
    uint64_t rhs = *(const uint64_t *)b;
    return (lhs > rhs) - (lhs < rhs);
}

static uint64_t percentile(const uint64_t *sorted, size_t count, size_t percent) {
    return sorted[(count * percent + 99) / 100 - 1];
}

static void print_stats(uint64_t *latency, size_t count, size_t warmups) {
    qsort(latency, count, sizeof(*latency), compare_latency);
    printf("{\"samples\": %zu, \"warmups\": %zu, "
        "\"p50_ns\": %" PRIu64 ", \"p95_ns\": %" PRIu64 ", \"p99_ns\": %" PRIu64 "}",
        count, warmups, percentile(latency, count, 50),
        percentile(latency, count, 95), percentile(latency, count, 99));
}

static void read_sysctl(const char *name, void *value, size_t size) {
    if (sysctlbyname(name, value, &size, NULL, 0) != 0)
        err(1, "read %s", name);
}

static void print_string_field(const char *key, const char *value) {
    printf("  \"%s\": \"", key);
    for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
        if (*p < 0x20)
            printf("\\u%04x", (unsigned)*p);
        else {
            if (*p == '"' || *p == '\\')
                putchar('\\');
            putchar(*p);
        }
    }
    puts("\",");
}

int main(int argc, char **argv) {
    if (argc != 3)
        errx(2, "usage: tests/bench/run");

    static char fixture[snapshot_lines * 128];
    uint64_t parse[parse_samples], encode[snapshot_samples], decode[snapshot_samples];
    uint64_t round_trip[socket_samples];
    size_t parse_bytes = make_fixture(fixture, sizeof(fixture), parse_lines);
    measure_parse(fixture, parse_bytes, parse);
    size_t snapshot_input_bytes = make_fixture(fixture, sizeof(fixture), snapshot_lines);
    struct snapshot_info snapshot = measure_snapshot(fixture, snapshot_input_bytes, encode, decode);
    struct socket_info socket = measure_socket(round_trip);

    char model[128], chip[128], os[64], os_build[64];
    uint64_t memory = 0;
    read_sysctl("hw.model", model, sizeof(model));
    read_sysctl("machdep.cpu.brand_string", chip, sizeof(chip));
    read_sysctl("hw.memsize", &memory, sizeof(memory));
    read_sysctl("kern.osproductversion", os, sizeof(os));
    read_sysctl("kern.osversion", os_build, sizeof(os_build));
    GhosttyOptimizeMode engine_mode;
    check(ghostty_build_info(GHOSTTY_BUILD_INFO_OPTIMIZE, &engine_mode), "read engine build mode");
    const char *engine_modes[] = {
        [GHOSTTY_OPTIMIZE_DEBUG] = "Debug",
        [GHOSTTY_OPTIMIZE_RELEASE_SAFE] = "ReleaseSafe",
        [GHOSTTY_OPTIMIZE_RELEASE_SMALL] = "ReleaseSmall",
        [GHOSTTY_OPTIMIZE_RELEASE_FAST] = "ReleaseFast",
    };
    if ((unsigned)engine_mode >= sizeof(engine_modes) / sizeof(engine_modes[0]))
        errx(1, "unknown engine build mode");

    puts("{\n  \"schema_version\": 1,");
    print_string_field("hardware_model", model);
    print_string_field("cpu", chip);
    printf("  \"memory_bytes\": %" PRIu64 ",\n", memory);
#if defined(__arm64__)
    print_string_field("architecture", "arm64");
#else
    print_string_field("architecture", "x86_64");
#endif
    print_string_field("macos_version", os);
    print_string_field("macos_build", os_build);
    print_string_field("power_source", argv[1]);
    print_string_field("low_power_mode", argv[2]);
    print_string_field("compiler", __clang_version__);
    print_string_field("build_mode", "-O3");
    print_string_field("engine_version", ghostty_version());
    print_string_field("engine_build_mode", engine_modes[engine_mode]);
    printf("  \"terminal\": {\"columns\": %d, \"rows\": %d, \"scrollback_limit_bytes\": %zu, "
        "\"continuation_limit_bytes\": %zu, \"write_chunk_bytes\": %d},\n",
        columns, rows, scrollback_limit, continuation_limit, write_chunk);
    printf("  \"parse\": {\"input_bytes\": %zu, \"input_lines\": %d, \"latency\": ",
        parse_bytes, parse_lines);
    print_stats(parse, parse_samples, terminal_warmups);
    printf("},\n  \"snapshot\": {\"input_bytes\": %zu, \"input_lines\": %d, "
        "\"history_rows\": %zu, \"encoded_bytes\": %zu,\n    \"encode\": ",
        snapshot_input_bytes, snapshot_lines, snapshot.history_rows, snapshot.bytes);
    print_stats(encode, snapshot_samples, terminal_warmups);
    printf(",\n    \"decode\": ");
    print_stats(decode, snapshot_samples, terminal_warmups);
    printf("},\n  \"socket\": {\"payload_bytes\": %d, \"send_buffer_bytes\": %d, "
        "\"receive_buffer_bytes\": %d,\n    \"round_trip\": ",
        socket_bytes, socket.send_buffer, socket.receive_buffer);
    print_stats(round_trip, socket_samples, socket_warmups);
    puts("}\n}");
    return fflush(stdout) == 0 ? 0 : 1;
}
