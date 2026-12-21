// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation
import Testing

@Suite("XNAT transfer rates")
struct XNATDownloadRateTests {
    @Test("Rolling throughput combines payload bytes and decays to zero during a stall")
    func rollingRate() {
        let meter = XNATDownloadRate(start: 0)
        for second in 1...10 {
            meter.record(1_000_000)
            #expect(meter.snapshot(at: Double(second)).bytesPerSecond == 1_000_000)
        }
        #expect(meter.snapshot(at: 11).bytesPerSecond == 800_000)
        for second in 12...15 { _ = meter.snapshot(at: Double(second)) }
        let idle = meter.snapshot(at: 16)
        #expect(idle.bytesPerSecond == 0 && idle.bytes == 10_000_000)
    }

    @Test("Independent requests, duplicate callbacks and request resets do not distort received bytes")
    func requestCounters() {
        let meter = XNATDownloadRate(start: 0)
        let first = XNATDownloadByteCounter { meter.record($0) }
        let second = XNATDownloadByteCounter { meter.record($0) }
        for value: Int64 in [0, 100, 100, 300, 0, 50, -1] { first.update(value) }
        second.update(1_000)
        second.update(1_500)
        #expect(meter.snapshot(at: 1).bytes == 1_850)
        #expect(meter.snapshot(at: 1).bytesPerSecond == 1_850)
    }

    @Test("Concurrent callbacks retain all bytes and configuration stays within supported bounds")
    func concurrentCounters() {
        let meter = XNATDownloadRate(start: 0)
        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in meter.record(100) }
        #expect(meter.snapshot(at: 1).bytes == 100_000)
        #expect(XNATDownloads.defaultConcurrency == 2)
        #expect(XNATDownloads.concurrencyLimit(0) == 1)
        #expect(XNATDownloads.concurrencyLimit(99) == 6)
    }
}
