import Foundation

/// How a sync measures each output's latency.
public enum SyncMethod: String, Codable, Sendable {
    /// The Mac's microphone hears a chirp from each speaker. Speakers only.
    case mic
    /// The listener taps when they hear a click from each device in turn. Works for anything they
    /// can hear, including hearing aids and implant processors, which the microphone can't.
    case tap
}

/// What the window shows while a sync runs.
public struct SyncStatus: Equatable, Sendable {
    public var method: SyncMethod
    /// Short lowercase text, such as "tap when you hear it".
    public var message: String
    /// The device being measured, when one is.
    public var side: Side?
    /// Taps or steps done for the current device, and how many there are.
    public var step: Int
    public var total: Int
}

/// The outcome of the last sync, kept until delays are edited by hand.
public struct SyncResult: Equatable, Sendable {
    public var method: SyncMethod
    /// Measured latency per side in ms (tap results include the listener's reaction time,
    /// which is the same for every device and cancels out).
    public var latencies: [Side: Double]
    public var delays: [Side: Int]
    /// True when the delays came from each device's saved lag instead of a sync just now.
    public var fromSavedLags = false
}

/// Tap sync bookkeeping, free of timers and audio so it can be tested directly.
///
/// Each device plays `clicksPerDevice` clicks at random intervals, so the listener reacts instead of
/// tapping along to a beat. A tap counts when it lands 80 ms to 1.5 s after the click leaves the
/// device's renderer; the rest is ignored as a guess or a miss.
public struct TapSync: Sendable {
    public static let clicksPerDevice = 8
    public static let minTaps = 5
    public static let gapSeconds = 1.3...2.6
    public static let acceptMs = 80.0...1500.0
    /// Median absolute deviation above this means the taps were too uneven to trust.
    public static let maxSpreadMs = 60.0

    public let order: [Side]
    public private(set) var deviceIndex = 0
    public private(set) var clicksPlayed = 0
    public private(set) var lags: [Side: [Double]] = [:]

    public init(order: [Side]) { self.order = order }

    public var current: Side? { deviceIndex < order.count ? order[deviceIndex] : nil }
    public var isFinished: Bool { current == nil }

    /// Records a tap's lag behind the click. Returns false when it's outside the accepted window.
    public mutating func record(lagMs: Double) -> Bool {
        guard let side = current, TapSync.acceptMs.contains(lagMs) else { return false }
        lags[side, default: []].append(lagMs)
        return true
    }

    /// Marks the current click done, tapped or not, and moves to the next device after the last one.
    public mutating func clickDone() {
        guard current != nil else { return }
        clicksPlayed += 1
        if clicksPlayed >= TapSync.clicksPerDevice {
            deviceIndex += 1
            clicksPlayed = 0
        }
    }

    /// Median lag per side, or why a side couldn't be measured.
    public func latencies() -> (latencies: [Side: Double], failures: [Side: String]) {
        var latencies: [Side: Double] = [:]
        var failures: [Side: String] = [:]
        for side in order {
            let values = lags[side] ?? []
            guard values.count >= TapSync.minTaps else {
                failures[side] = "only \(values.count) of \(TapSync.clicksPerDevice) taps"
                continue
            }
            let median = KyberSync.median(values)
            let spread = KyberSync.median(values.map { abs($0 - median) })
            guard spread <= TapSync.maxSpreadMs else {
                failures[side] = "taps were uneven"
                continue
            }
            latencies[side] = median
        }
        return (latencies, failures)
    }
}

public enum KyberSync {
    /// The method whose saved lags cover every device, preferring mic (it doesn't depend on the
    /// listener). Nil when no single method covers them all.
    public static func savedMethod(for memories: [DeviceMemory]) -> SyncMethod? {
        guard !memories.isEmpty else { return nil }
        return [SyncMethod.mic, .tap].first { method in memories.allSatisfy { $0.lag(method) != nil } }
    }

    /// Delays that line every device up with the slowest one: the slowest gets 0 ms.
    public static func delays(latencies: [Side: Double]) -> [Side: Int] {
        guard let slowest = latencies.values.max() else { return [:] }
        return latencies.mapValues { min(max(Int((slowest - $0).rounded()), 0), DeviceMemory.maxDelayMs) }
    }

    public static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
