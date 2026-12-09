@testable import ChillItCore
import Foundation
import Testing

struct BenchmarkTests {
    @Test
    func nearestRankPercentiles() {
        let values: [Double] = [5, 1, 4, 2, 3, 10, 9, 8, 7, 6]
        #expect(Benchmark.percentile(values, 50) == 5)
        #expect(Benchmark.percentile(values, 95) == 10)
        #expect(Benchmark.percentile(values, 0) == 1)
        #expect(Benchmark.percentile([42], 95) == 42)
        #expect(Benchmark.percentile([], 50) == nil)
    }

    @Test
    func processStartIsInThePast() throws {
        #if os(macOS) || os(Windows)
        let elapsed = try #require(Benchmark.millisecondsSinceProcessStart())
        #expect(elapsed > 0 && elapsed < 24 * 3_600_000)
        #endif
    }

    @Test
    func samplesRoundTripAsJSONLines() throws {
        let sample = Benchmark.Sample(scenario: "open", milliseconds: [1.5, 2])
        let line = sample.jsonLine()
        #expect(!line.contains("\n"))
        #expect(try JSONDecoder().decode(Benchmark.Sample.self, from: Data(line.utf8)) == sample)
    }
}
