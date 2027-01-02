import Dispatch
import Foundation

// Keep fixtures and validation outside the timed section. Holding a snapshot
// through the edit measures Swift's copy-on-write cost separately.
enum Workload: String, CaseIterable {
    case unchanged, edit, sharedEdit
}

func measure(_ workload: Workload, count: Int) {
    let history = (0..<count).map { TerminalLine(id: LineID(UInt64($0)), text: "row \($0)") }
    let original = Array(history.suffix(40))
    var edited = original
    edited[39] = TerminalLine(id: original[39].id, text: "edited")
    var cache = TerminalRetainedContent(lines: history)
    var samples: [UInt64] = []

    for pass in 0..<510 {
        let input = workload == .unchanged || pass % 2 == 1 ? original : edited
        let snapshot = workload == .sharedEdit ? cache : nil
        let start = DispatchTime.now().uptimeNanoseconds
        let changed = cache.merge(input)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if let snapshot {
            precondition(snapshot.lines.last != cache.lines.last)
        }
        precondition(changed == (workload != .unchanged))
        precondition(cache.lines.count == count && cache.lines.suffix(40).elementsEqual(input))
        if pass >= 10 { samples.append(elapsed) }
    }
    precondition(cache.lines == history)
    samples.sort()
    func micros(_ percentile: Int) -> Double {
        Double(samples[samples.count * percentile / 100 - 1]) / 1_000
    }
    print("\(workload.rawValue) rows=\(count) n=\(samples.count) p50_us=\(micros(50)) p95_us=\(micros(95)) p99_us=\(micros(99))")
}

for count in [40, 2_000, 20_000] {
    for workload in Workload.allCases { measure(workload, count: count) }
}
