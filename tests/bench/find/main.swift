import Foundation
import Dispatch

struct Hit {
    let row: Int
    let index: Int
    let column: Int
    let length: Int
}

@inline(never)
func project(_ session: FindSession, _ frame: [TerminalLine]) -> [Hit] {
    #if INDEXED
    var result: [Hit] = []
    session.forEachMatch(in: frame) { row, index, match in
        result.append(Hit(row: row, index: index, column: match.startColumn, length: match.cellLength))
    }
    return result
    #else
    return session.matches.enumerated().compactMap { index, match in
        guard let row = frame.firstIndex(where: { $0.id == match.lineID }) else { return nil }
        return Hit(row: row, index: index, column: match.startColumn, length: match.cellLength)
    }
    #endif
}

func line(_ id: Int, _ text: String) -> FindLine {
    FindLine(id: LineID(UInt64(id)), text: text)
}

func finish(_ session: inout FindSession) {
    while session.searchStep(budgetSeconds: 0.004) {}
}

func report(_ name: String, _ samples: [UInt64]) {
    let sorted = samples.sorted()
    func us(_ percentile: Double) -> Double {
        let rank = Int(ceil(percentile * Double(sorted.count))) - 1
        return Double(sorted[max(0, rank)]) / 1000.0
    }
    print("\(name) samples=\(samples.count) p50_us=\(us(0.50)) p95_us=\(us(0.95)) p99_us=\(us(0.99))")
}

func run() {
    #if INDEXED
    print("Patched search and indexed projection")
    #else
    print("Upstream search and firstIndex projection")
    #endif
    var rewrite = FindSession()
    rewrite.setContent([line(1, "ERROR")], version: 1)
    rewrite.update(query: "ERROR")
    finish(&rewrite)
    precondition(rewrite.matchCount == 1)
    rewrite.setContent([line(1, "OK")], version: 2)
    finish(&rewrite)
    print("Remaining hits after ERROR becomes OK under the same ID: \(rewrite.matchCount)")
    #if INDEXED
    precondition(rewrite.matchCount == 0)
    #endif
    let count = 20_000
    let frame = ((count - 40)..<count).map { TerminalLine(id: LineID(UInt64($0)), cells: []) }
    for dense in [false, true] {
        let rows = (0..<count).map { line($0, dense || $0 == count - 1 ? "xxxxxxxxxx" : "----------") }
        let expectedCount = dense ? 200_000 : 10
        var scanTimes: [UInt64] = []
        var session = FindSession()
        for _ in 0..<5 {
            session = FindSession()
            session.setContent(rows, version: 1)
            session.update(query: "x")
            let start = DispatchTime.now().uptimeNanoseconds
            finish(&session)
            scanTimes.append(DispatchTime.now().uptimeNanoseconds - start)
            precondition(session.matchCount == expectedCount)
        }
        let label = dense ? "dense" : "sparse"
        print("\(label) whole-scan median_us=\(Double(scanTimes.sorted()[2]) / 1000.0)")
        // Include the cost of checking an unchanged scanned prefix, which
        // runs outside the scan budget when a new snapshot arrives.
        var refreshTimes: [UInt64] = []
        for version in 2...111 {
            let start = DispatchTime.now().uptimeNanoseconds
            session.setContent(rows, version: UInt64(version))
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(session.scannedLineCount == count && session.matchCount == expectedCount)
            if version >= 12 { refreshTimes.append(elapsed) }
        }
        report("\(label) unchanged-prefix", refreshTimes)

        var samples: [UInt64] = []
        for pass in 0..<510 {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = project(session, frame)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(result.count == (dense ? 400 : 10))
            for (offset, hit) in result.enumerated() {
                precondition(hit.index == expectedCount - result.count + offset)
                precondition(hit.row == (dense ? offset / 10 : 39))
                precondition(hit.column == offset % 10 && hit.length == 1)
            }
            if pass >= 10 { samples.append(elapsed) }
        }
        report("\(label) projection", samples)
    }
}
run()
