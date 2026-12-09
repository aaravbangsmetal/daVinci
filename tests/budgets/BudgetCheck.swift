import Foundation

// P15.1: compare harness reports with the committed baseline in
// `baselines.json`. A report is only a gate when its schema and sample counts
// are present, so a truncated or missing run fails instead of passing empty.

struct Baseline: Decodable {
    struct Profile: Decodable {
        let timingScale: Double
        let p50Scale: Double

        enum CodingKeys: String, CodingKey {
            case timingScale = "timing_scale"
            case p50Scale = "p50_timing_scale"
        }
    }

    struct Pacing: Decodable {
        let evidence: String
        let idleWaitP99MaxUs: Double
        let frameWorkTargetUs: Double
        let minSamples: Int

        enum CodingKeys: String, CodingKey {
            case evidence
            case idleWaitP99MaxUs = "idle_wait_p99_max_us"
            case frameWorkTargetUs = "frame_work_target_us"
            case minSamples = "min_samples"
        }
    }

    struct Terminal: Decodable {
        let evidence: String
        let factor: Double
        let recordedP99Ns: [String: Double]
        let minSamples: [String: Int]

        enum CodingKeys: String, CodingKey {
            case evidence
            case factor
            case recordedP99Ns = "recorded_p99_ns"
            case minSamples = "min_samples"
        }
    }

    struct Power: Decodable {
        let evidence: String
        let projected24hMaxPercent: Double
        let cpuFractionMax: Double

        enum CodingKeys: String, CodingKey {
            case evidence
            case projected24hMaxPercent = "projected_24h_max_percent"
            case cpuFractionMax = "cpu_fraction_max"
        }
    }

    struct Memory: Decodable {
        let evidence: String
        let totalMaxMib: Double

        enum CodingKeys: String, CodingKey {
            case evidence
            case totalMaxMib = "total_max_mib"
        }
    }

    let schema: String
    let profiles: [String: Profile]
    let pacing: Pacing
    let terminal: Terminal
    let power: Power
    let memory: Memory
}

struct PacingReport: Decodable {
    struct Summary: Decodable {
        let samples: Int
        let p50: Double
        let p99: Double
        let max: Double
    }

    struct Case: Decodable {
        let hz: Double
        let scenario: String
        let wait: Summary
        let present: Summary
        let inputToPresent: Summary
    }

    let schema: String
    let cases: [Case]

    enum CodingKeys: String, CodingKey {
        case schema
        case cases
    }
}

struct TerminalReport: Decodable {
    struct Latency: Decodable {
        let samples: Int
        let p99Ns: Double

        enum CodingKeys: String, CodingKey {
            case samples
            case p99Ns = "p99_ns"
        }
    }

    struct Parse: Decodable {
        let latency: Latency
    }

    struct Snapshot: Decodable {
        let encode: Latency
        let decode: Latency
    }

    struct Socket: Decodable {
        let roundTrip: Latency

        enum CodingKeys: String, CodingKey {
            case roundTrip = "round_trip"
        }
    }

    let schemaVersion: Int
    let parse: Parse
    let snapshot: Snapshot
    let socket: Socket

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case parse
        case snapshot
        case socket
    }
}

struct PowerReport: Decodable {
    struct Battery: Decodable {
        let present: Bool
        let charging: Bool
        let externalConnected: Bool

        enum CodingKeys: String, CodingKey {
            case present
            case charging
            case externalConnected = "external_connected"
        }
    }

    struct Total: Decodable {
        let cpuMilliseconds: Double

        enum CodingKeys: String, CodingKey {
            case cpuMilliseconds = "cpu_milliseconds"
        }
    }

    let schema: String
    let durationSeconds: Double
    let battery: Battery
    let total: Total
    let projected24hPercent: Double?
    let pass: Bool

    enum CodingKeys: String, CodingKey {
        case schema
        case durationSeconds = "duration_seconds"
        case battery
        case total
        case projected24hPercent = "projected_24h_percent"
        case pass
    }
}

struct MemoryReport: Decodable {
    let schema: String
    let totalMib: Double

    enum CodingKeys: String, CodingKey {
        case schema
        case totalMib = "total_mib"
    }
}

func formatted(_ value: Double) -> String {
    String(format: "%.1f", value)
}

func atMost(_ value: Double, _ limit: Double, _ label: String, _ failures: inout [String]) {
    if !value.isFinite {
        failures.append("\(label): not a finite number")
    } else if value > limit {
        failures.append("\(label): \(formatted(value)) > \(formatted(limit))")
    }
}

func atLeast(_ value: Int, _ minimum: Int, _ label: String, _ failures: inout [String]) {
    if value < minimum {
        failures.append("\(label): \(value) samples < \(minimum)")
    }
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if sorted.count % 2 == 0 {
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
    return sorted[middle]
}

// The gate runs the pacing harness several times and checks the median of each
// case's frame work. One scheduler stall or one loaded run among the three
// cannot decide the result; the sample-count and idle fast-path checks still
// apply to every run.
func evaluatePacing(
    _ reports: [PacingReport],
    baseline: Baseline,
    scale: Double,
    p50Scale: Double
) -> [String] {
    var failures: [String] = []
    if reports.isEmpty {
        failures.append("pacing: no reports")
        return failures
    }
    let frameLimit = baseline.pacing.frameWorkTargetUs * scale
    let frameP50Limit = baseline.pacing.frameWorkTargetUs * p50Scale

    struct Key: Hashable {
        let rate: Int
        let scenario: String
    }
    var caseSets: [Set<Key>] = []
    var presentP50: [Key: [Double]] = [:]
    var presentP99: [Key: [Double]] = [:]

    for report in reports {
        if report.schema != "davinci.pacing.v1" {
            failures.append("pacing: unexpected schema \(report.schema)")
        }
        var cases = Set<Key>()
        var idleRates = Set<Int>()
        for item in report.cases {
            let rate = Int(item.hz.rounded())
            let key = Key(rate: rate, scenario: item.scenario)
            let prefix = "pacing \(rate)Hz \(item.scenario)"
            cases.insert(key)
            atLeast(item.wait.samples, baseline.pacing.minSamples, "\(prefix) wait", &failures)
            atLeast(item.present.samples, baseline.pacing.minSamples, "\(prefix) present", &failures)
            if item.scenario == "idle" {
                idleRates.insert(rate)
                // The idle fast path presents immediately; a display-link wait
                // here means the link kept ticking while nothing changed.
                atMost(
                    item.wait.p99,
                    baseline.pacing.idleWaitP99MaxUs,
                    "\(prefix) wait p99 us",
                    &failures
                )
            }
            presentP50[key, default: []].append(item.present.p50)
            presentP99[key, default: []].append(item.present.p99)
        }
        for rate in [60, 120] where !idleRates.contains(rate) {
            failures.append("pacing: missing \(rate)Hz idle case")
        }
        caseSets.append(cases)
    }

    if let first = caseSets.first, caseSets.contains(where: { $0 != first }) {
        failures.append("pacing: every run must contain the same cases")
    }

    let keys = caseSets.first ?? []
    for key in keys.sorted(by: {
        ($0.rate, $0.scenario) < ($1.rate, $1.scenario)
    }) {
        let prefix = "pacing \(key.rate)Hz \(key.scenario)"
        guard let p50 = presentP50[key], let p99 = presentP99[key],
              p50.count == reports.count, p99.count == reports.count
        else {
            failures.append("pacing: \(key.scenario) is missing from a run")
            continue
        }
        atMost(
            median(p50),
            frameP50Limit,
            "\(prefix) frame work p50 us (median of \(reports.count) runs)",
            &failures
        )
        atMost(
            median(p99),
            frameLimit,
            "\(prefix) frame work p99 us (median of \(reports.count) runs)",
            &failures
        )
    }
    return failures
}

func evaluateTerminal(_ report: TerminalReport, baseline: Baseline) -> [String] {
    var failures: [String] = []
    if report.schemaVersion != 1 {
        failures.append("terminal: unexpected schema_version \(report.schemaVersion)")
    }
    let factor = baseline.terminal.factor
    let metrics: [(String, Int, Double)] = [
        ("parse", report.parse.latency.samples, report.parse.latency.p99Ns),
        ("encode", report.snapshot.encode.samples, report.snapshot.encode.p99Ns),
        ("decode", report.snapshot.decode.samples, report.snapshot.decode.p99Ns),
        ("socket", report.socket.roundTrip.samples, report.socket.roundTrip.p99Ns),
    ]
    for (name, samples, p99) in metrics {
        guard let recorded = baseline.terminal.recordedP99Ns[name] else {
            failures.append("terminal: baseline has no \(name) p99")
            continue
        }
        if let minimum = baseline.terminal.minSamples[name] {
            atLeast(samples, minimum, "terminal \(name)", &failures)
        }
        atMost(p99, recorded * factor, "terminal \(name) p99 ns", &failures)
    }
    return failures
}

func evaluatePower(_ report: PowerReport, baseline: Baseline) -> [String] {
    var failures: [String] = []
    if report.schema != "davinci.power.v1" {
        failures.append("power: unexpected schema \(report.schema)")
    }
    if !report.pass {
        failures.append("power: harness reported pass=false")
    }
    if !report.battery.present || report.battery.charging || report.battery.externalConnected {
        failures.append("power: not an idle battery run")
    }
    guard let projected = report.projected24hPercent else {
        failures.append("power: no battery projection")
        return failures
    }
    atMost(
        projected,
        baseline.power.projected24hMaxPercent,
        "power projected 24h percent",
        &failures
    )
    if report.durationSeconds > 0 {
        let fraction = report.total.cpuMilliseconds / (report.durationSeconds * 1000)
        atMost(fraction, baseline.power.cpuFractionMax, "power CPU fraction of one core", &failures)
    } else {
        failures.append("power: non-positive duration")
    }
    return failures
}

func evaluateMemory(_ report: MemoryReport, baseline: Baseline) -> [String] {
    var failures: [String] = []
    if report.schema != "davinci.memory.v1" {
        failures.append("memory: unexpected schema \(report.schema)")
    }
    atMost(report.totalMib, baseline.memory.totalMaxMib, "memory total MiB", &failures)
    return failures
}

func makePacingCase(
    _ hz: Double,
    _ scenario: String,
    wait: Double,
    samples: Int = 700,
    p50: Double? = nil,
    present: Double,
    max: Double? = nil
) -> PacingReport.Case {
    PacingReport.Case(
        hz: hz,
        scenario: scenario,
        wait: .init(samples: samples, p50: wait, p99: wait, max: wait),
        present: .init(samples: samples, p50: p50 ?? present, p99: present, max: max ?? present),
        inputToPresent: .init(samples: samples, p50: wait + present, p99: wait + present, max: wait + present)
    )
}

func expect(_ condition: Bool, _ label: String, _ failures: inout [String]) {
    if !condition {
        failures.append("self-test: \(label)")
    }
}

func selfTest(baseline: Baseline) -> Int {
    let scale = baseline.profiles["ci"]?.timingScale ?? 1
    let p50Scale = baseline.profiles["ci"]?.p50Scale ?? 1
    let frameLimit = baseline.pacing.frameWorkTargetUs * scale
    let frameP50Limit = baseline.pacing.frameWorkTargetUs * p50Scale
    var failures: [String] = []

    let goodPacing = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(60, "saturated", wait: 700, present: 3500),
        ]
    )
    expect(evaluatePacing([goodPacing], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty, "good pacing passes", &failures)

    let waitingIdle = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 16_666, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
        ]
    )
    expect(
        !evaluatePacing([waitingIdle], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "idle display-link wait fails",
        &failures
    )

    let slowFrame = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(60, "saturated", wait: 700, present: frameLimit + 1),
        ]
    )
    expect(
        !evaluatePacing([slowFrame], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "over-budget frame work fails",
        &failures
    )

    let slowMedian = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(
                60,
                "saturated",
                wait: 700,
                p50: frameP50Limit + 1,
                present: 4000
            ),
        ]
    )
    expect(
        !evaluatePacing([slowMedian], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "over-budget median frame work fails",
        &failures
    )

    let singleStall = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(60, "saturated", wait: 700, present: 3500, max: 200_000),
        ]
    )
    expect(
        evaluatePacing([singleStall], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "a single 200 ms stall passes",
        &failures
    )

    let thinReport = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, samples: 92, present: 4000),
            makePacingCase(120, "idle", wait: 0, samples: 92, present: 4000),
            makePacingCase(60, "saturated", wait: 700, samples: 92, present: 3500),
        ]
    )
    expect(
        !evaluatePacing([thinReport], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "too few samples fails even when p99 is clean",
        &failures
    )
    expect(
        !evaluatePacing(
            [goodPacing, thinReport, goodPacing],
            baseline: baseline,
            scale: scale,
            p50Scale: p50Scale
        ).isEmpty,
        "one thin run of three fails even when the median is clean",
        &failures
    )

    let stalledRun = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(60, "saturated", wait: 700, present: 200_000),
        ]
    )
    expect(
        evaluatePacing(
            [goodPacing, stalledRun, goodPacing],
            baseline: baseline,
            scale: scale,
            p50Scale: p50Scale
        ).isEmpty,
        "one stalled run of three passes on the median",
        &failures
    )

    let slowRun = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(60, "saturated", wait: 700, present: frameLimit + 1),
        ]
    )
    expect(
        !evaluatePacing(
            [goodPacing, slowRun, slowRun],
            baseline: baseline,
            scale: scale,
            p50Scale: p50Scale
        ).isEmpty,
        "two over-budget runs of three fail on the median",
        &failures
    )

    let twiceTarget = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [
            makePacingCase(60, "idle", wait: 0, present: 4000),
            makePacingCase(120, "idle", wait: 0, present: 4000),
            makePacingCase(
                60,
                "saturated",
                wait: 700,
                p50: baseline.pacing.frameWorkTargetUs * 2,
                present: baseline.pacing.frameWorkTargetUs * 2
            ),
        ]
    )
    expect(
        !evaluatePacing([twiceTarget, twiceTarget, twiceTarget], baseline: baseline, scale: 1, p50Scale: 1).isEmpty,
        "twice the frame target fails the release profile",
        &failures
    )

    let missingIdle = PacingReport(
        schema: "davinci.pacing.v1",
        cases: [makePacingCase(60, "saturated", wait: 700, present: 3500)]
    )
    expect(
        !evaluatePacing([missingIdle], baseline: baseline, scale: scale, p50Scale: p50Scale).isEmpty,
        "missing idle case fails",
        &failures
    )

    let goodTerminal = TerminalReport(
        schemaVersion: 1,
        parse: .init(latency: .init(samples: 500, p99Ns: 100_000)),
        snapshot: .init(
            encode: .init(samples: 300, p99Ns: 1_000_000),
            decode: .init(samples: 300, p99Ns: 5_000_000)
        ),
        socket: .init(roundTrip: .init(samples: 4_000, p99Ns: 10_000))
    )
    expect(evaluateTerminal(goodTerminal, baseline: baseline).isEmpty, "good terminal passes", &failures)

    let slowTerminal = TerminalReport(
        schemaVersion: 1,
        parse: .init(latency: .init(samples: 500, p99Ns: 1_000_000_000)),
        snapshot: goodTerminal.snapshot,
        socket: goodTerminal.socket
    )
    expect(
        !evaluateTerminal(slowTerminal, baseline: baseline).isEmpty,
        "over-budget parse fails",
        &failures
    )

    let goodPower = PowerReport(
        schema: "davinci.power.v1",
        durationSeconds: 120,
        battery: .init(present: true, charging: false, externalConnected: false),
        total: .init(cpuMilliseconds: 0.2),
        projected24hPercent: 0.002,
        pass: true
    )
    expect(evaluatePower(goodPower, baseline: baseline).isEmpty, "good power passes", &failures)

    let hotPower = PowerReport(
        schema: "davinci.power.v1",
        durationSeconds: 120,
        battery: .init(present: true, charging: false, externalConnected: false),
        total: .init(cpuMilliseconds: 0.2),
        projected24hPercent: 2,
        pass: false
    )
    expect(!evaluatePower(hotPower, baseline: baseline).isEmpty, "over-budget power fails", &failures)

    let busyPower = PowerReport(
        schema: "davinci.power.v1",
        durationSeconds: 120,
        battery: .init(present: true, charging: false, externalConnected: false),
        total: .init(cpuMilliseconds: 120 * 1000 * 0.006),
        projected24hPercent: 0.002,
        pass: true
    )
    expect(!evaluatePower(busyPower, baseline: baseline).isEmpty, "over-budget CPU fails", &failures)

    let noBattery = PowerReport(
        schema: "davinci.power.v1",
        durationSeconds: 120,
        battery: .init(present: false, charging: false, externalConnected: true),
        total: .init(cpuMilliseconds: 0.2),
        projected24hPercent: nil,
        pass: true
    )
    expect(!evaluatePower(noBattery, baseline: baseline).isEmpty, "missing projection fails", &failures)

    let goodMemory = MemoryReport(schema: "davinci.memory.v1", totalMib: 322)
    expect(evaluateMemory(goodMemory, baseline: baseline).isEmpty, "good memory passes", &failures)

    let heavyMemory = MemoryReport(schema: "davinci.memory.v1", totalMib: 700)
    expect(!evaluateMemory(heavyMemory, baseline: baseline).isEmpty, "over-budget memory fails", &failures)

    if failures.isEmpty {
        print("budget self-test: all checks passed")
        return 0
    }
    for failure in failures {
        print(failure)
    }
    return 1
}

func usage() {
    print("""
    usage: BudgetCheck --baselines FILE [--profile ci|release] [--self-test]
           BudgetCheck --baselines FILE [--profile PROFILE] \\
             [--pacing FILE]... [--terminal FILE] [--power FILE] [--memory FILE]
    """)
}

@main
struct BudgetCheck {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        var baselinePath: String?
        var profileName = "release"
        var pacingPaths: [String] = []
        var terminalPath: String?
        var powerPath: String?
        var memoryPath: String?
        var runSelfTest = false

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func value() -> String? {
                guard index + 1 < arguments.count else { return nil }
                index += 1
                return arguments[index]
            }
            switch argument {
            case "--baselines":
                baselinePath = value()
            case "--profile":
                profileName = value() ?? profileName
            case "--pacing":
                if let path = value() {
                    pacingPaths.append(path)
                }
            case "--terminal":
                terminalPath = value()
            case "--power":
                powerPath = value()
            case "--memory":
                memoryPath = value()
            case "--self-test":
                runSelfTest = true
            case "--help", "-h":
                usage()
                return
            default:
                FileHandle.standardError.write(Data("budget-check: unknown argument \(argument)\n".utf8))
                usage()
                exit(2)
            }
            index += 1
        }

        guard let baselinePath else {
            FileHandle.standardError.write(Data("budget-check: --baselines is required\n".utf8))
            exit(2)
        }
        let baseline: Baseline
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: baselinePath))
            baseline = try JSONDecoder().decode(Baseline.self, from: data)
        } catch {
            FileHandle.standardError.write(Data("budget-check: cannot read baselines: \(error)\n".utf8))
            exit(2)
        }
        guard baseline.schema == "davinci.budgets.v1" else {
            FileHandle.standardError.write(Data("budget-check: unexpected baseline schema\n".utf8))
            exit(2)
        }
        guard let profile = baseline.profiles[profileName] else {
            FileHandle.standardError.write(Data("budget-check: unknown profile \(profileName)\n".utf8))
            exit(2)
        }

        if runSelfTest {
            exit(Int32(selfTest(baseline: baseline)))
        }

        var failures: [String] = []
        var reportCount = 0

        func load<T: Decodable>(_ path: String, as type: T.Type, name: String) -> T? {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                return try JSONDecoder().decode(type, from: data)
            } catch {
                failures.append("\(name): cannot read report: \(error)")
                return nil
            }
        }

        if !pacingPaths.isEmpty {
            reportCount += 1
            var reports: [PacingReport] = []
            for path in pacingPaths {
                if let report = load(path, as: PacingReport.self, name: "pacing") {
                    reports.append(report)
                }
            }
            if reports.count == pacingPaths.count {
                let result = evaluatePacing(
                    reports,
                    baseline: baseline,
                    scale: profile.timingScale,
                    p50Scale: profile.p50Scale
                )
                if result.isEmpty {
                    let runs = reports.count == 1 ? "1 run" : "\(reports.count) runs, median"
                    print("budget: pacing ok (\(reports[0].cases.count) cases, \(runs), \(profileName) profile)")
                } else {
                    print("budget: pacing FAIL")
                    failures.append(contentsOf: result)
                }
            }
        }
        if let terminalPath {
            reportCount += 1
            if let report = load(terminalPath, as: TerminalReport.self, name: "terminal") {
                let result = evaluateTerminal(report, baseline: baseline)
                if result.isEmpty {
                    print("budget: terminal ok (4 metrics, \(baseline.terminal.factor)x recorded p99)")
                } else {
                    print("budget: terminal FAIL")
                    failures.append(contentsOf: result)
                }
            }
        }
        if let powerPath {
            reportCount += 1
            if let report = load(powerPath, as: PowerReport.self, name: "power") {
                let result = evaluatePower(report, baseline: baseline)
                if result.isEmpty {
                    print("budget: power ok")
                } else {
                    print("budget: power FAIL")
                    failures.append(contentsOf: result)
                }
            }
        }
        if let memoryPath {
            reportCount += 1
            if let report = load(memoryPath, as: MemoryReport.self, name: "memory") {
                let result = evaluateMemory(report, baseline: baseline)
                if result.isEmpty {
                    print("budget: memory ok (\(formatted(report.totalMib)) MiB)")
                } else {
                    print("budget: memory FAIL")
                    failures.append(contentsOf: result)
                }
            }
        }

        if reportCount == 0 {
            FileHandle.standardError.write(Data("budget-check: no reports supplied\n".utf8))
            exit(2)
        }
        if !failures.isEmpty {
            fflush(stdout)
            for failure in failures {
                FileHandle.standardError.write(Data("  \(failure)\n".utf8))
            }
            exit(1)
        }
    }
}
