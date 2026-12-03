// Idle power probe for the daemon and app.
//
// The probe samples proc_pid_rusage(2) before and after an idle window and
// reports the deltas as JSON. It reads the current power source and the
// battery's design capacity from IOKit, projects the measured energy over a
// full day and fails when that projection reaches 1% of the design capacity.
//
// Build with:
//   xcrun clang -std=c11 -O2 -Wall -Wextra -Werror \
//       -mmacosx-version-min=14.0 -framework IOKit -framework CoreFoundation \
//       tests/power/power.c -o power
//
// This is a measurement tool, not part of the daemon or app. It never logs
// terminal contents, input, environment values or tokens.

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <errno.h>
#include <libproc.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_PROCESSES 16
#define ROLE_MAX 32
#define SOURCE_MAX 32
#define IDLE_DAY_PERCENT 1.0

struct process_arg {
    char role[ROLE_MAX];
    pid_t pid;
};

struct rusage_sample {
    uint64_t energy_nj;
    uint64_t pkg_idle_wakeups;
    uint64_t interrupt_wakeups;
    uint64_t user_ns;
    uint64_t system_ns;
    uint64_t footprint_bytes;
};

struct process_delta {
    char role[ROLE_MAX];
    pid_t pid;
    struct rusage_sample start;
    struct rusage_sample end;
};

struct battery_info {
    bool present;
    bool charging;
    bool external_connected;
    char source[SOURCE_MAX];
    long long design_mah;
    long long design_mv;
    long long current_percent;
    long long max_percent;
    double design_joules;
};

static void usage(FILE *out)
{
    fprintf(out,
        "usage: power [options]\n"
        "  --pid <role=pid>     process to measure; repeat up to %d times\n"
        "  --duration <seconds> idle sample window (default 120, minimum 1)\n"
        "  --no-fail            report a projection above the threshold but exit 0\n"
        "  --require-battery    fail when no battery is available for projection\n"
        "  --self-test          run the deterministic checks and exit\n"
        "  -h, --help           show this help\n",
        MAX_PROCESSES);
}

static long long registryNumber(io_service_t service, CFStringRef key)
{
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (value == NULL)
        return -1;
    long long result = -1;
    if (CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue(value, kCFNumberLongLongType, &result);
    CFRelease(value);
    return result;
}

/// A registry boolean as 1 or 0, or -1 when the key is absent. IOKit stores
/// some battery flags as CFBoolean and others as CFNumber, so accept both.
static int registryBoolean(io_service_t service, CFStringRef key)
{
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (value == NULL)
        return -1;
    int result = -1;
    if (CFGetTypeID(value) == CFBooleanGetTypeID())
        result = CFBooleanGetValue(value) ? 1 : 0;
    else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
        long long number = 0;
        if (CFNumberGetValue(value, kCFNumberLongLongType, &number))
            result = number != 0 ? 1 : 0;
    }
    CFRelease(value);
    return result;
}

/// Design energy in joules from a milliamp-hour capacity and millivolt rating.
/// One mAh at one volt is 3.6 joules, and mV is 1/1000 V.
static double designJoulesFromCapacity(long long mah, long long mv)
{
    if (mah <= 0 || mv <= 0)
        return 0.0;
    return (double)mah * (double)mv * 0.0036;
}

static void readBattery(struct battery_info *battery)
{
    memset(battery, 0, sizeof(*battery));
    battery->design_mah = -1;
    battery->design_mv = -1;
    battery->current_percent = -1;
    battery->max_percent = -1;
    strncpy(battery->source, "Unknown", sizeof(battery->source) - 1);

    CFTypeRef sources = IOPSCopyPowerSourcesInfo();
    if (sources != NULL) {
        CFArrayRef list = IOPSCopyPowerSourcesList(sources);
        if (list != NULL) {
            if (CFArrayGetCount(list) > 0) {
                CFDictionaryRef description = IOPSGetPowerSourceDescription(
                    sources, CFArrayGetValueAtIndex(list, 0));
                if (description != NULL) {
                    CFStringRef state = CFDictionaryGetValue(
                        description, CFSTR(kIOPSPowerSourceStateKey));
                    if (state != NULL && CFGetTypeID(state) == CFStringGetTypeID())
                        CFStringGetCString(state, battery->source,
                                           sizeof(battery->source), kCFStringEncodingUTF8);
                    battery->present = true;
                }
            }
            CFRelease(list);
        }
        CFRelease(sources);
    }

    // The smart-battery registry carries rated capacity and voltage. The
    // power-source API only reports a percentage of the current maximum.
    io_service_t smart = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (smart != 0) {
        battery->design_mah = registryNumber(smart, CFSTR("DesignCapacity"));
        battery->design_mv = registryNumber(smart, CFSTR("Voltage"));
        battery->current_percent = registryNumber(smart, CFSTR("CurrentCapacity"));
        battery->max_percent = registryNumber(smart, CFSTR("MaxCapacity"));
        battery->charging = registryBoolean(smart, CFSTR("IsCharging")) > 0;
        battery->external_connected = registryBoolean(smart, CFSTR("ExternalConnected")) > 0;
        IOObjectRelease(smart);
        battery->present = true;
    }

    battery->design_joules = designJoulesFromCapacity(
        battery->design_mah, battery->design_mv);
}

static int sampleProcess(pid_t pid, struct rusage_sample *sample)
{
    struct rusage_info_v6 info;
    memset(&info, 0, sizeof(info));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&info) != 0)
        return -1;
    sample->energy_nj = info.ri_energy_nj;
    sample->pkg_idle_wakeups = info.ri_pkg_idle_wkups;
    sample->interrupt_wakeups = info.ri_interrupt_wkups;
    sample->user_ns = info.ri_user_time;
    sample->system_ns = info.ri_system_time;
    sample->footprint_bytes = info.ri_phys_footprint;
    return 0;
}

/// Energy in nanojoules projected to a full day, as a percentage of the
/// usable design energy. Returns a negative value when the projection is not
/// defined, for example on a Mac without a battery.
static double projectDayPercent(uint64_t energy_nj, double seconds, double design_joules)
{
    if (seconds <= 0.0 || design_joules <= 0.0)
        return -1.0;
    double day_joules = (double)energy_nj / 1e9 * (86400.0 / seconds);
    return day_joules / design_joules * 100.0;
}

static bool exceedsThreshold(double percent)
{
    return percent >= IDLE_DAY_PERCENT;
}

static bool roleIsSafe(const char *role)
{
    size_t length = strlen(role);
    if (length == 0 || length >= ROLE_MAX)
        return false;
    for (size_t i = 0; i < length; i++) {
        char c = role[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-'))
            return false;
    }
    return true;
}

static int parsePidArg(const char *text, struct process_arg *out)
{
    const char *equal = strchr(text, '=');
    if (equal == NULL || equal == text || equal[1] == '\0')
        return -1;

    size_t role_length = (size_t)(equal - text);
    if (role_length >= ROLE_MAX)
        return -1;
    memcpy(out->role, text, role_length);
    out->role[role_length] = '\0';
    if (!roleIsSafe(out->role))
        return -1;

    errno = 0;
    char *end = NULL;
    long value = strtol(equal + 1, &end, 10);
    if (errno != 0 || end == equal + 1 || *end != '\0' || value <= 0 || value > INT32_MAX)
        return -1;
    out->pid = (pid_t)value;
    return 0;
}

static void sleepSeconds(double seconds)
{
    struct timespec request;
    request.tv_sec = (time_t)seconds;
    request.tv_nsec = (long)((seconds - (double)request.tv_sec) * 1e9);
    while (nanosleep(&request, &request) != 0 && errno == EINTR)
        ;
}

static double monotonicSeconds(void)
{
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

static uint64_t saturatingDelta(uint64_t end, uint64_t start)
{
    return end >= start ? end - start : 0;
}

static int runSelfTest(void)
{
    int failures = 0;
#define CHECK(condition, message)                                              \
    do {                                                                       \
        if (!(condition)) {                                                    \
            fprintf(stderr, "self-test failed: %s\n", message);               \
            failures++;                                                        \
        }                                                                      \
    } while (0)

    // Battery arithmetic: 4,563 mAh at 11,662 mV is about 191.6 kJ.
    double energy = designJoulesFromCapacity(4563, 11662);
    double expected = 4563.0 * 11662.0 * 0.0036;
    CHECK(energy > expected - 0.001 && energy < expected + 0.001,
          "design energy from capacity");
    CHECK(designJoulesFromCapacity(0, 11662) == 0.0, "zero capacity has no energy");
    CHECK(designJoulesFromCapacity(4563, -1) == 0.0, "negative voltage has no energy");

    // A 10 J idle day is exactly 1% of a 1,000 J design capacity.
    CHECK(projectDayPercent(10000000000ULL, 86400.0, 1000.0) == 1.0,
          "one percent projection boundary");
    CHECK(!exceedsThreshold(0.999), "below the boundary passes");
    CHECK(exceedsThreshold(1.0), "the boundary fails");
    CHECK(exceedsThreshold(1.001), "above the boundary fails");
    CHECK(projectDayPercent(0, 86400.0, 1000.0) == 0.0, "zero energy projects to zero");
    CHECK(projectDayPercent(1, 0.0, 1000.0) < 0.0, "zero duration is undefined");
    CHECK(projectDayPercent(1, 86400.0, 0.0) < 0.0, "no battery is undefined");
    CHECK(!exceedsThreshold(-1.0), "an undefined projection does not fail");

    // Idle over a short window scales to the same daily projection.
    double short_window = projectDayPercent(10000000ULL, 86.4, 1000.0);
    CHECK(short_window > 0.9999 && short_window < 1.0001,
          "projection is independent of window length");

    struct process_arg parsed;
    CHECK(parsePidArg("daemon=123", &parsed) == 0 && parsed.pid == 123 &&
              strcmp(parsed.role, "daemon") == 0, "parse a well-formed process");
    CHECK(parsePidArg("app=0", &parsed) != 0, "reject pid zero");
    CHECK(parsePidArg("app=-7", &parsed) != 0, "reject a negative pid");
    CHECK(parsePidArg("app=12x", &parsed) != 0, "reject a trailing character");
    CHECK(parsePidArg("=123", &parsed) != 0, "reject an empty role");
    CHECK(parsePidArg("daemon123", &parsed) != 0, "reject a missing separator");
    CHECK(parsePidArg("bad role=123", &parsed) != 0, "reject an unsafe role");

    struct rusage_sample self;
    CHECK(sampleProcess(getpid(), &self) == 0, "sample the calling process");
    CHECK(self.footprint_bytes > 0, "self sample has a footprint");

    // A reaped child proves the missing-process failure path.
    pid_t child = fork();
    if (child == 0)
        _exit(0);
    if (child > 0) {
        int status = 0;
        (void)waitpid(child, &status, 0);
        struct rusage_sample dead;
        CHECK(sampleProcess(child, &dead) != 0, "reject a process that is gone");
    } else {
        CHECK(false, "fork a child for the missing-process check");
    }

    if (failures == 0)
        printf("self-test: all checks passed\n");
    else
        printf("self-test: %d check(s) failed\n", failures);
    return failures == 0 ? 0 : 1;
#undef CHECK
}

int main(int argc, char **argv)
{
    struct process_arg processes[MAX_PROCESSES];
    size_t process_count = 0;
    double duration = 120.0;
    bool no_fail = false;
    bool require_battery = false;

    for (int i = 1; i < argc; i++) {
        const char *arg = argv[i];
        if (strcmp(arg, "--self-test") == 0) {
            return runSelfTest();
        } else if (strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0) {
            usage(stdout);
            return 0;
        } else if (strcmp(arg, "--no-fail") == 0) {
            no_fail = true;
        } else if (strcmp(arg, "--require-battery") == 0) {
            require_battery = true;
        } else if (strcmp(arg, "--pid") == 0) {
            if (i + 1 >= argc || process_count == MAX_PROCESSES) {
                fprintf(stderr, "power: --pid needs a role=pid value (max %d)\n",
                        MAX_PROCESSES);
                return 2;
            }
            if (parsePidArg(argv[++i], &processes[process_count]) != 0) {
                fprintf(stderr, "power: invalid --pid value: %s\n", argv[i]);
                return 2;
            }
            process_count++;
        } else if (strcmp(arg, "--duration") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "power: --duration needs a value\n");
                return 2;
            }
            errno = 0;
            char *end = NULL;
            duration = strtod(argv[++i], &end);
            if (errno != 0 || end == argv[i] || *end != '\0' || duration < 1.0 ||
                duration > 86400.0) {
                fprintf(stderr, "power: --duration must be between 1 and 86400 seconds\n");
                return 2;
            }
        } else {
            fprintf(stderr, "power: unknown argument: %s\n", arg);
            usage(stderr);
            return 2;
        }
    }

    if (process_count == 0) {
        fprintf(stderr, "power: at least one --pid role=pid is required\n");
        usage(stderr);
        return 2;
    }

    struct process_delta deltas[MAX_PROCESSES];
    memset(deltas, 0, sizeof(deltas));
    for (size_t i = 0; i < process_count; i++) {
        strncpy(deltas[i].role, processes[i].role, ROLE_MAX - 1);
        deltas[i].pid = processes[i].pid;
        if (sampleProcess(deltas[i].pid, &deltas[i].start) != 0) {
            fprintf(stderr, "power: cannot sample pid %d (%s): %s\n",
                    (int)deltas[i].pid, deltas[i].role, strerror(errno));
            return 1;
        }
    }

    struct battery_info battery;
    readBattery(&battery);
    if (battery.present && battery.external_connected) {
        fprintf(stderr, "power: warning: external power is connected; "
                        "the idle day projection is not a battery discharge "
                        "measurement\n");
    }

    double start = monotonicSeconds();
    sleepSeconds(duration);
    double elapsed = monotonicSeconds() - start;

    for (size_t i = 0; i < process_count; i++) {
        if (sampleProcess(deltas[i].pid, &deltas[i].end) != 0) {
            fprintf(stderr, "power: pid %d (%s) exited during the idle window\n",
                    (int)deltas[i].pid, deltas[i].role);
            return 1;
        }
    }

    uint64_t total_energy_nj = 0;
    uint64_t total_pkg_wakeups = 0;
    uint64_t total_interrupt_wakeups = 0;
    uint64_t total_cpu_ns = 0;

    printf("{\n");
    printf("  \"schema\": \"davinci.power.v1\",\n");
    printf("  \"duration_seconds\": %.3f,\n", elapsed);
    printf("  \"power_source\": \"%s\",\n", battery.source);
    printf("  \"battery\": {\n");
    printf("    \"present\": %s,\n", battery.present ? "true" : "false");
    printf("    \"charging\": %s,\n", battery.charging ? "true" : "false");
    printf("    \"external_connected\": %s,\n", battery.external_connected ? "true" : "false");
    printf("    \"design_capacity_mah\": %lld,\n", battery.design_mah);
    printf("    \"design_voltage_mv\": %lld,\n", battery.design_mv);
    printf("    \"design_energy_joules\": %.3f,\n", battery.design_joules);
    printf("    \"current_percent\": %lld,\n", battery.current_percent);
    printf("    \"max_percent\": %lld\n", battery.max_percent);
    printf("  },\n");
    printf("  \"threshold_percent\": %.1f,\n", IDLE_DAY_PERCENT);
    printf("  \"processes\": [\n");

    for (size_t i = 0; i < process_count; i++) {
        uint64_t energy_nj = saturatingDelta(deltas[i].end.energy_nj, deltas[i].start.energy_nj);
        uint64_t pkg_wakeups = saturatingDelta(
            deltas[i].end.pkg_idle_wakeups, deltas[i].start.pkg_idle_wakeups);
        uint64_t interrupt_wakeups = saturatingDelta(
            deltas[i].end.interrupt_wakeups, deltas[i].start.interrupt_wakeups);
        uint64_t user_ns = saturatingDelta(deltas[i].end.user_ns, deltas[i].start.user_ns);
        uint64_t system_ns = saturatingDelta(deltas[i].end.system_ns, deltas[i].start.system_ns);

        total_energy_nj += energy_nj;
        total_pkg_wakeups += pkg_wakeups;
        total_interrupt_wakeups += interrupt_wakeups;
        total_cpu_ns += user_ns + system_ns;

        printf("    {\n");
        printf("      \"role\": \"%s\",\n", deltas[i].role);
        printf("      \"pid\": %d,\n", (int)deltas[i].pid);
        printf("      \"energy_joules\": %.9f,\n", (double)energy_nj / 1e9);
        printf("      \"package_idle_wakeups\": %llu,\n", (unsigned long long)pkg_wakeups);
        printf("      \"interrupt_wakeups\": %llu,\n", (unsigned long long)interrupt_wakeups);
        printf("      \"cpu_milliseconds\": %.3f,\n", (double)(user_ns + system_ns) / 1e6);
        printf("      \"footprint_bytes\": %llu\n", (unsigned long long)deltas[i].end.footprint_bytes);
        printf("    }%s\n", i + 1 == process_count ? "" : ",");
    }

    double total_energy_j = (double)total_energy_nj / 1e9;
    double projected = projectDayPercent(total_energy_nj, elapsed, battery.design_joules);
    bool failed = battery.present && exceedsThreshold(projected);

    printf("  ],\n");
    printf("  \"total\": {\n");
    printf("    \"energy_joules\": %.9f,\n", total_energy_j);
    printf("    \"package_idle_wakeups\": %llu,\n", (unsigned long long)total_pkg_wakeups);
    printf("    \"interrupt_wakeups\": %llu,\n", (unsigned long long)total_interrupt_wakeups);
    printf("    \"cpu_milliseconds\": %.3f\n", (double)total_cpu_ns / 1e6);
    printf("  },\n");
    if (projected < 0.0)
        printf("  \"projected_24h_percent\": null,\n");
    else
        printf("  \"projected_24h_percent\": %.6f,\n", projected);
    printf("  \"pass\": %s\n", failed ? "false" : "true");
    printf("}\n");

    if (!battery.present) {
        fprintf(stderr, "power: no battery found; energy cannot be projected "
                        "against a design capacity\n");
        if (require_battery)
            return 1;
    } else if (failed) {
        fprintf(stderr,
                "power: projected idle use %.3f%% of the battery per day "
                "reaches the %.1f%% limit\n",
                projected, IDLE_DAY_PERCENT);
        if (!no_fail)
            return 1;
    }

    return 0;
}
