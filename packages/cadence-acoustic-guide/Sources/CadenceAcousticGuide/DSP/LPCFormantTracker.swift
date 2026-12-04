import Accelerate
import Foundation

/// Vocal-tract LPC formant tracker (pre-emphasis, Hamming window, vDSP autocorrelation,
/// Levinson-Durbin recursion, and Aberth-Ehrlich complex polynomial root extraction).
struct LPCFormantTracker {
    let sampleRate: Double
    let order: Int
    let preEmphasis: Float

    private var hammingWindow: [Float] = []

    init(sampleRate: Double, orderOverride: Int? = nil, preEmphasis: Float = 0.97) {
        self.sampleRate = sampleRate
        self.preEmphasis = preEmphasis
        if let override = orderOverride {
            self.order = min(max(override, 6), 24)
        } else {
            // Praat / Markel & Gray rule for children's vocal tracts:
            // ~2 poles per kHz of Nyquist (i.e. order ≈ fs_kHz: 12 at 12 kHz for 5–6 formants/tilt),
            // avoiding excess pole pairs that lock onto high-F0 child harmonics.
            let autoOrder = Int((sampleRate / 1_000.0).rounded())
            self.order = min(max(autoOrder, 10), 16)
        }
    }

    /// Computes normalized autocorrelation voicing strength in the human/child pitch range (75–600 Hz).
    mutating func voicingStrength(for frame: [Float]) -> Double {
        let n = frame.count
        guard n >= 32 else { return 0.0 }

        // Remove DC offset so DC bias does not inflate autocorrelation.
        var mean: Float = 0
        vDSP_meanv(frame, 1, &mean, vDSP_Length(n))
        var zeroMean = [Float](repeating: 0, count: n)
        var negMean = -mean
        vDSP_vsadd(frame, 1, &negMean, &zeroMean, 1, vDSP_Length(n))

        var energy: Float = 0
        vDSP_dotpr(zeroMean, 1, zeroMean, 1, &energy, vDSP_Length(n))
        guard energy > 1e-12 else { return 0.0 }

        let minLag = max(2, Int((sampleRate / 600.0).rounded(.down)))
        let maxLag = min(n / 2, Int((sampleRate / 75.0).rounded(.up)))
        guard minLag < maxLag else { return 0.0 }

        var maxNormalizedCorr: Double = 0.0
        zeroMean.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for lag in minLag...maxLag {
                let len = n - lag
                var dot: Float = 0
                var e1: Float = 0
                var e2: Float = 0
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &dot, vDSP_Length(len))
                vDSP_dotpr(base, 1, base, 1, &e1, vDSP_Length(len))
                vDSP_dotpr(base.advanced(by: lag), 1, base.advanced(by: lag), 1, &e2, vDSP_Length(len))
                let denom = sqrt(Double(e1) * Double(e2))
                if denom > 1e-12 {
                    let norm = Double(dot) / denom
                    if norm > maxNormalizedCorr {
                        maxNormalizedCorr = norm
                    }
                }
            }
        }
        return min(max(maxNormalizedCorr, 0.0), 1.0)
    }

    /// Estimates F1, F2, and F3 (with bandwidths) from a frame at `sampleRate`.
    mutating func estimateFormants(for frame: [Float]) -> FormantEstimate {
        let n = frame.count
        guard n > order + 8 else { return FormantEstimate() }

        // 1. Pre-emphasis: y[n] = x[n] - alpha * x[n - 1]
        var emphasized = [Float](repeating: 0, count: n)
        emphasized[0] = frame[0]
        if n > 1 {
            var negAlpha = -preEmphasis
            frame.withUnsafeBufferPointer { src in
                emphasized.withUnsafeMutableBufferPointer { dst in
                    guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                    vDSP_vsma(
                        s,
                        1,
                        &negAlpha,
                        s.advanced(by: 1),
                        1,
                        d.advanced(by: 1),
                        1,
                        vDSP_Length(n - 1)
                    )
                }
            }
        }

        // 2. Apply Hamming window
        if hammingWindow.count != n {
            hammingWindow = [Float](repeating: 0, count: n)
            vDSP_hamm_window(&hammingWindow, vDSP_Length(n), 0)
        }
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(emphasized, 1, hammingWindow, 1, &windowed, 1, vDSP_Length(n))

        // 3. Autocorrelation R[0...order] in Double precision via vDSP_vspdp + vDSP_dotprD
        // (avoids Float32 accumulation loss when weak high formants like F3 in /w/ are 40–60 dB below F1).
        var windowedDouble = [Double](repeating: 0.0, count: n)
        vDSP_vspdp(windowed, 1, &windowedDouble, 1, vDSP_Length(n))

        var autocorr = [Double](repeating: 0.0, count: order + 1)
        windowedDouble.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for lag in 0...order {
                var dot: Double = 0
                vDSP_dotprD(base, 1, base.advanced(by: lag), 1, &dot, vDSP_Length(n - lag))
                autocorr[lag] = dot
            }
        }

        guard autocorr[0] > 1e-14 else { return FormantEstimate() }
        // Tiny -80 dB diagonal ridge prevents numerical singularity on pure-tone signals without burying weak F3.
        autocorr[0] *= 1.00000001

        // 4. Levinson-Durbin recursion in Double precision
        guard let lpc = levinsonDurbin(autocorr: autocorr, order: order) else {
            return FormantEstimate()
        }

        // 5. Find roots of A(z) = z^p + a[1] z^{p-1} + ... + a[p]
        let roots = findPolynomialRootsAberth(coefficients: lpc)

        // 6. Convert conjugate pole pairs (im > 0) to (frequency, bandwidth) candidates
        struct PoleCandidate {
            let frequency: Double
            let bandwidth: Double
        }

        let nyquist = sampleRate * 0.5
        let maxFreq = min(5_500.0, nyquist * 0.94)
        var strictCandidates: [PoleCandidate] = []
        var relaxedCandidates: [PoleCandidate] = []

        for root in roots {
            guard root.im > 1e-7 else { continue }
            let mag = hypot(root.re, root.im)
            guard mag > 0.35 && mag < 1.05 else { continue }
            let clampedMag = min(mag, 0.999999)
            let freq = atan2(root.im, root.re) * (sampleRate / (2.0 * Double.pi))
            let bw = -log(clampedMag) * (sampleRate / Double.pi)

            guard freq >= 240.0 && freq <= maxFreq else { continue }
            // Reject broad non-resonant tilt/valley poles (low Q = freq / bw) while keeping genuine formants
            // (voiced F1–F3 bandwidths are typically 50–280 Hz).
            if bw < 360.0 && bw < 0.55 * freq {
                strictCandidates.append(PoleCandidate(frequency: freq, bandwidth: bw))
            }
            if bw < 1_200.0 && bw < 1.10 * freq {
                relaxedCandidates.append(PoleCandidate(frequency: freq, bandwidth: bw))
            }
        }

        let candidates = (strictCandidates.count >= 3 ? strictCandidates : relaxedCandidates)
            .sorted { $0.frequency < $1.frequency }

        guard !candidates.isEmpty else { return FormantEstimate() }

        // Select F1, F2, F3 with mild minimum-spacing enforcement to prevent duplicate root artifacts.
        var picked: [PoleCandidate] = []
        for candidate in candidates {
            if let last = picked.last, candidate.frequency - last.frequency < 140.0 {
                // Keep the sharper (narrower bandwidth) pole if two roots nearly coincide.
                if candidate.bandwidth < last.bandwidth {
                    picked[picked.count - 1] = candidate
                }
                continue
            }
            picked.append(candidate)
            if picked.count == 3 { break }
        }

        let f1 = picked.count > 0 ? picked[0] : nil
        let f2 = picked.count > 1 ? picked[1] : nil
        let f3 = picked.count > 2 ? picked[2] : nil

        return FormantEstimate(
            f1Hz: f1?.frequency,
            f2Hz: f2?.frequency,
            f3Hz: f3?.frequency,
            b1Hz: f1?.bandwidth,
            b2Hz: f2?.bandwidth,
            b3Hz: f3?.bandwidth
        )
    }

    // MARK: - Levinson-Durbin

    /// Solves Toeplitz normal equations for `A(z) = 1 + a[1] z^-1 + ... + a[p] z^-p`.
    func levinsonDurbin(autocorr r: [Double], order p: Int) -> [Double]? {
        guard r.count > p, r[0] > 0 else { return nil }
        var a = [Double](repeating: 0.0, count: p + 1)
        var aNext = [Double](repeating: 0.0, count: p + 1)
        a[0] = 1.0
        var error = r[0]

        for i in 1...p {
            var acc = r[i]
            if i > 1 {
                for j in 1..<i {
                    acc += a[j] * r[i - j]
                }
            }
            guard error > 1e-15 else { return nil }
            let k = -acc / error
            if !k.isFinite || abs(k) >= 0.99999 {
                // Reflection coefficient out of strict stability unit disk; stop early cleanly.
                break
            }

            aNext[0] = 1.0
            if i > 1 {
                for j in 1..<i {
                    aNext[j] = a[j] + k * a[i - j]
                }
            }
            aNext[i] = k
            for j in 0...i {
                a[j] = aNext[j]
            }
            error *= (1.0 - k * k)
        }
        return a
    }

    // MARK: - Complex Polynomial Root Finder (Aberth-Ehrlich)

    struct Complex: Sendable {
        var re: Double
        var im: Double

        @inline(__always) static func + (lhs: Complex, rhs: Complex) -> Complex {
            Complex(re: lhs.re + rhs.re, im: lhs.im + rhs.im)
        }
        @inline(__always) static func - (lhs: Complex, rhs: Complex) -> Complex {
            Complex(re: lhs.re - rhs.re, im: lhs.im - rhs.im)
        }
        @inline(__always) static func * (lhs: Complex, rhs: Complex) -> Complex {
            Complex(
                re: lhs.re * rhs.re - lhs.im * rhs.im,
                im: lhs.re * rhs.im + lhs.im * rhs.re
            )
        }
        @inline(__always) static func / (lhs: Complex, rhs: Complex) -> Complex {
            let denom = rhs.re * rhs.re + rhs.im * rhs.im
            guard denom > 1e-30 else { return Complex(re: 0, im: 0) }
            return Complex(
                re: (lhs.re * rhs.re + lhs.im * rhs.im) / denom,
                im: (lhs.im * rhs.re - lhs.re * rhs.im) / denom
            )
        }
        @inline(__always) var magnitude: Double {
            hypot(re, im)
        }
    }

    /// Finds all complex roots of monic polynomial `z^p + a[1]*z^{p-1} + ... + a[p] = 0`.
    func findPolynomialRootsAberth(coefficients a: [Double]) -> [Complex] {
        // Trim trailing near-zero coefficients (which correspond to trivial roots at z = 0).
        var degree = a.count - 1
        while degree > 0 && abs(a[degree]) < 1e-15 {
            degree -= 1
        }
        guard degree >= 1 else { return [] }

        // Initial guesses placed asymmetrically around radius 0.85 (LPC poles lie inside unit circle).
        var roots = [Complex](repeating: Complex(re: 0, im: 0), count: degree)
        let twoPi = 2.0 * Double.pi
        for k in 0..<degree {
            let angle = twoPi * Double(k) / Double(degree) + 0.1370778389
            let radius = 0.85 + 0.05 * Double(k % 3)
            roots[k] = Complex(re: radius * cos(angle), im: radius * sin(angle))
        }

        let maxIterations = 60
        let tolerance = 1e-9

        for _ in 0..<maxIterations {
            var maxStep = 0.0
            for k in 0..<degree {
                let z = roots[k]
                // Evaluate P(z) and P'(z) simultaneously via Horner's method.
                var pVal = Complex(re: a[0], im: 0.0)
                var dVal = Complex(re: 0.0, im: 0.0)
                for i in 1...degree {
                    dVal = dVal * z + pVal
                    pVal = pVal * z + Complex(re: a[i], im: 0.0)
                }

                if pVal.magnitude < 1e-14 { continue }
                let newton = pVal / dVal

                var aberthSum = Complex(re: 0.0, im: 0.0)
                for j in 0..<degree where j != k {
                    let diff = z - roots[j]
                    if diff.magnitude > 1e-14 {
                        aberthSum = aberthSum + (Complex(re: 1.0, im: 0.0) / diff)
                    }
                }

                let denom = Complex(re: 1.0, im: 0.0) - newton * aberthSum
                let step = denom.magnitude > 1e-14 ? (newton / denom) : newton
                roots[k] = z - step
                let stepMag = step.magnitude
                if stepMag > maxStep {
                    maxStep = stepMag
                }
            }
            if maxStep < tolerance {
                break
            }
        }
        return roots
    }
}
