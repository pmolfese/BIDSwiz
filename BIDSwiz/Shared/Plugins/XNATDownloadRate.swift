// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import Foundation

/// Records application payload bytes, including retransfers after a retry.
/// Sampling continues while idle so a stalled connection falls to zero.
final class XNATDownloadRate: @unchecked Sendable {
    struct Snapshot {
        let bytes: Int64
        let bytesPerSecond: Double
    }
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var samples: [(time: TimeInterval, bytes: Int64)]

    init(start: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        samples = [(start, 0)]
    }

    func record(_ count: Int64) {
        guard count > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        let (sum, overflow) = bytes.addingReportingOverflow(count)
        bytes = overflow ? Int64.max : sum
    }

    func snapshot(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        if time > samples.last!.time { samples.append((time, bytes)) }
        while samples.count > 2 && samples[1].time <= time - 5 { samples.removeFirst() }
        let first = samples[0]
        let elapsed = time - first.time
        return Snapshot(bytes: bytes, bytesPerSecond: elapsed > 0 ? Double(bytes - first.bytes) / elapsed : 0)
    }
}

/// URLSession reports cumulative bytes for each request, not byte deltas.
final class XNATDownloadByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: Int64 = 0
    private let received: (Int64) -> Void
    init(received: @escaping (Int64) -> Void) { self.received = received }

    func update(_ count: Int64) {
        guard count >= 0 else { return }
        lock.lock(); defer { lock.unlock() }
        let delta = count >= previous ? count - previous : count
        previous = count
        if delta > 0 { received(delta) }
    }
}
