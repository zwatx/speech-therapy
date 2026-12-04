import Foundation

/// Deterministic audio signal generators for acoustic guide verification tests.
enum SignalSynth {
    /// Deterministic xorshift64* PRNG for repeatable white noise without platform randomness drift.
    struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64 = 0x5EED_CAFE_1234_5678) {
            self.state = seed == 0 ? 1 : seed
        }

        mutating func nextUInt64() -> UInt64 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            return state &* 0x2545_F491_4F6C_DD1D
        }

        /// Uniform Float in [-1, 1].
        mutating func nextUnitFloat() -> Float {
            let u = Double(nextUInt64() >> 11) / Double(1 << 53)
            return Float(u * 2.0 - 1.0)
        }
    }

    /// Formant specification (center frequency and bandwidth in Hz).
    struct Formant {
        let frequencyHz: Double
        let bandwidthHz: Double
    }

    /// Synthesizes a voiced vowel/rhotic signal by passing a periodic glottal pulse train
    /// through a cascade of 2nd-order all-pole vocal-tract resonators (Klatt-style cascade).
    static func formantVowel(
        formants: [Formant],
        f0Hz: Double = 220.0,
        durationSeconds: Double = 0.35,
        sampleRate: Double,
        amplitude: Float = 0.25
    ) -> [Float] {
        let count = Int((durationSeconds * sampleRate).rounded())
        guard count > 0 else { return [] }

        // 1. Periodic glottal-like pulse train (mildly band-limited impulse with -6 dB/oct roll-off)
        var x = [Double](repeating: 0.0, count: count)
        let periodSamples = sampleRate / f0Hz
        var nextPulse = 0.0
        for i in 0..<count {
            if Double(i) >= nextPulse {
                x[i] = 1.0
                nextPulse += periodSamples
            }
        }

        // Glottal shaping + lip radiation combined (~ -6 dB/octave gentle tilt: single leaky integrator)
        let glottalPole = exp(-2.0 * Double.pi * 100.0 / sampleRate)
        var yPrev = 0.0
        for i in 0..<count {
            let y = x[i] + glottalPole * yPrev
            x[i] = y
            yPrev = y
        }

        // 2. Cascade 2nd-order all-pole resonators for each formant below 0.48 * sampleRate
        for formant in formants where formant.frequencyHz < sampleRate * 0.48 {
            let r = exp(-Double.pi * formant.bandwidthHz / sampleRate)
            let theta = 2.0 * Double.pi * formant.frequencyHz / sampleRate
            let a1 = -2.0 * r * cos(theta)
            let a2 = r * r
            // Unit-DC-like gain scaling so cascade stays well-conditioned
            let gain = 1.0 + a1 + a2

            var y1 = 0.0
            var y2 = 0.0
            for i in 0..<count {
                let y = gain * x[i] - a1 * y1 - a2 * y2
                x[i] = y
                y2 = y1
                y1 = y
            }
        }

        // Normalize to target RMS-ish peak amplitude after discarding initial 20 ms transient? Keep full length normalized.
        let peak = x.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 1e-12 ? (Double(amplitude) / peak) : 0.0
        return x.map { Float($0 * scale) }
    }

    /// Synthesizes a sum of pure sinusoids at given frequencies (for clean tonal formant checks).
    static func multiSine(
        frequenciesHz: [Double],
        durationSeconds: Double = 0.30,
        sampleRate: Double,
        amplitude: Float = 0.20
    ) -> [Float] {
        let count = Int((durationSeconds * sampleRate).rounded())
        guard count > 0, !frequenciesHz.isEmpty else { return [] }
        let perTone = Double(amplitude) / Double(frequenciesHz.count)
        let twoPi = 2.0 * Double.pi
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sampleRate
            var sum = 0.0
            for f in frequenciesHz {
                sum += sin(twoPi * f * t)
            }
            out[i] = Float(sum * perTone)
        }
        return out
    }

    /// Deterministic flat broadband white noise.
    static func whiteNoise(
        durationSeconds: Double = 0.35,
        sampleRate: Double,
        amplitude: Float = 0.15,
        seed: UInt64 = 0x1234_5678_9ABC_DEF0
    ) -> [Float] {
        let count = Int((durationSeconds * sampleRate).rounded())
        var rng = DeterministicRNG(seed: seed)
        return (0..<count).map { _ in rng.nextUnitFloat() * amplitude }
    }

    /// High-pass filtered white noise (cascaded 4th-order biquad Butterworth HPF).
    static func highPassNoise(
        cutoffHz: Double,
        durationSeconds: Double = 0.35,
        sampleRate: Double,
        amplitude: Float = 0.15,
        seed: UInt64 = 0xCAFE_BABE_1122_3344
    ) -> [Float] {
        let raw = whiteNoise(durationSeconds: durationSeconds, sampleRate: sampleRate, amplitude: 1.0, seed: seed)
        let stage1 = applyBiquad(raw, coefficients: biquadHighPass(cutoffHz: cutoffHz, q: 0.5411961, sampleRate: sampleRate))
        let stage2 = applyBiquad(stage1, coefficients: biquadHighPass(cutoffHz: cutoffHz, q: 1.3065630, sampleRate: sampleRate))
        return normalizeRMS(stage2, targetRMS: amplitude * 0.5)
    }

    /// Band-pass filtered white noise (cascaded 2-stage biquad BPF).
    static func bandPassNoise(
        centerHz: Double,
        q: Double = 3.0,
        durationSeconds: Double = 0.35,
        sampleRate: Double,
        amplitude: Float = 0.15,
        seed: UInt64 = 0xDEAD_BEEF_5566_7788
    ) -> [Float] {
        let raw = whiteNoise(durationSeconds: durationSeconds, sampleRate: sampleRate, amplitude: 1.0, seed: seed)
        let coeffs = biquadBandPass(centerHz: centerHz, q: q, sampleRate: sampleRate)
        let stage1 = applyBiquad(raw, coefficients: coeffs)
        let stage2 = applyBiquad(stage1, coefficients: coeffs)
        return normalizeRMS(stage2, targetRMS: amplitude * 0.5)
    }

    // MARK: - Biquad filter helpers

    private struct Biquad {
        let b0: Double, b1: Double, b2: Double
        let a1: Double, a2: Double
    }

    private static func biquadHighPass(cutoffHz: Double, q: Double, sampleRate: Double) -> Biquad {
        let w0 = 2.0 * Double.pi * min(cutoffHz, sampleRate * 0.45) / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha
        return Biquad(
            b0: ((1.0 + cosW) * 0.5) / a0,
            b1: -(1.0 + cosW) / a0,
            b2: ((1.0 + cosW) * 0.5) / a0,
            a1: (-2.0 * cosW) / a0,
            a2: (1.0 - alpha) / a0
        )
    }

    private static func biquadBandPass(centerHz: Double, q: Double, sampleRate: Double) -> Biquad {
        let w0 = 2.0 * Double.pi * min(centerHz, sampleRate * 0.45) / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha
        return Biquad(
            b0: alpha / a0,
            b1: 0.0,
            b2: -alpha / a0,
            a1: (-2.0 * cosW) / a0,
            a2: (1.0 - alpha) / a0
        )
    }

    private static func applyBiquad(_ input: [Float], coefficients c: Biquad) -> [Float] {
        var out = [Float](repeating: 0, count: input.count)
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<input.count {
            let x0 = Double(input[i])
            let y0 = c.b0 * x0 + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
            out[i] = Float(y0)
            x2 = x1; x1 = x0
            y2 = y1; y1 = y0
        }
        return out
    }

    private static func normalizeRMS(_ input: [Float], targetRMS: Float) -> [Float] {
        guard !input.isEmpty else { return [] }
        let sumSq = input.reduce(0.0) { $0 + Double($1) * Double($1) }
        let rms = sqrt(sumSq / Double(input.count))
        guard rms > 1e-12 else { return input }
        let scale = Float(Double(targetRMS) / rms)
        return input.map { $0 * scale }
    }
}
