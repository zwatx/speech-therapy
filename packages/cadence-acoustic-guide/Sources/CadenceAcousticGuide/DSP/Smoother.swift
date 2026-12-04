import Foundation

/// Running median filter followed by an exponential moving average (EMA).
///
/// The median stage rejects single-frame formant or peak outliers without blurring step changes;
/// the EMA stage produces a calm, low-jitter trajectory for the live visual meter.
struct MedianEMASmoother: Sendable {
    let windowSize: Int
    let alpha: Double
    let resetAfterInactiveFrames: Int

    private var window: [Double] = []
    private var emaValue: Double?
    private var inactiveFrames: Int = 0

    init(windowSize: Int, alpha: Double, resetAfterInactiveFrames: Int) {
        self.windowSize = max(1, windowSize)
        self.alpha = min(max(alpha, 0.01), 1.0)
        self.resetAfterInactiveFrames = max(1, resetAfterInactiveFrames)
    }

    /// Feeds a new raw observation (or `nil` when inactive/gated) and returns the smoothed value.
    /// When `holdBriefGap` is true (e.g. a 1–2 frame formant dropout during continuous voicing),
    /// holds the previous smoothed value briefly to prevent visual flicker.
    mutating func update(with value: Double?, holdBriefGap: Bool = false) -> Double? {
        guard let value, value.isFinite else {
            inactiveFrames += 1
            if inactiveFrames >= resetAfterInactiveFrames {
                reset()
                return nil
            }
            if holdBriefGap && inactiveFrames <= 2 {
                return emaValue
            }
            return nil
        }

        inactiveFrames = 0
        window.append(value)
        if window.count > windowSize {
            window.removeFirst()
        }

        let med = median(of: window)
        if let prev = emaValue {
            let next = alpha * med + (1.0 - alpha) * prev
            emaValue = next
            return next
        } else {
            emaValue = med
            return med
        }
    }

    var currentValue: Double? { emaValue }

    mutating func reset() {
        window.removeAll(keepingCapacity: true)
        emaValue = nil
        inactiveFrames = 0
    }

    private func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }
}
