import Accelerate
import Foundation

/// Results of a single-frame fricative/spectral FFT analysis.
struct SpectralMetrics: Sendable {
    /// Power-weighted spectral centroid in `[2 kHz, min(10 kHz, 0.49 * fs)]`, in Hz.
    let centroidHz: Double?
    /// Parabolically interpolated peak frequency of the smoothed power spectrum in `[2 kHz, highHz]`, in Hz.
    let peakHz: Double?
    /// Peak prominence in dB relative to the geometric-mean spectral floor across `[1.5 kHz, highHz]`.
    let peakProminenceDB: Double?
    /// Fraction of `[80 Hz, highHz]` energy residing in `[2 kHz, highHz]`.
    let fricativeBandEnergyRatio: Double
    /// Fraction of `[80 Hz, min(6 kHz, highHz)]` energy residing in `[80 Hz, 2 kHz]`.
    let lowBandEnergyRatio: Double
    /// Wiener spectral flatness (geometric mean / arithmetic mean) across `[80 Hz, min(6 kHz, highHz)]`.
    let lowToMidFlatness: Double
}

/// Real-FFT spectral analyzer powered by Accelerate `vDSP_fft_zrip`.
final class FricativeAnalyzer {
    private let sampleRate: Double
    private let frameLength: Int
    private let log2n: vDSP_Length
    private let fftSize: Int
    private let fftSetup: FFTSetup

    private let hannWindow: [Float]
    private var windowedBuffer: [Float]
    private var realBuffer: [Float]
    private var imagBuffer: [Float]
    private var powerSpectrum: [Float]
    private var binFrequencies: [Float]

    init(sampleRate: Double, frameLength: Int) {
        self.sampleRate = sampleRate
        self.frameLength = frameLength

        // Choose power-of-2 FFT size >= max(frameLength, 1024) for <= 24 Hz bin spacing at 48 kHz.
        let minFFT = sampleRate >= 32_000 ? 2_048 : 1_024
        let target = max(frameLength, minFFT)
        var log2Val: vDSP_Length = 10
        var size = 1 << log2Val
        while size < target {
            log2Val += 1
            size = 1 << log2Val
        }
        self.log2n = log2Val
        self.fftSize = size
        self.fftSetup = vDSP_create_fftsetup(log2Val, FFTRadix(kFFTRadix2))!

        var window = [Float](repeating: 0, count: frameLength)
        vDSP_hann_window(&window, vDSP_Length(frameLength), Int32(vDSP_HANN_NORM))
        self.hannWindow = window

        self.windowedBuffer = [Float](repeating: 0, count: size)
        let half = size / 2
        self.realBuffer = [Float](repeating: 0, count: half)
        self.imagBuffer = [Float](repeating: 0, count: half)
        self.powerSpectrum = [Float](repeating: 0, count: half + 1)

        let binHz = Float(sampleRate / Double(size))
        var freqs = [Float](repeating: 0, count: half + 1)
        var start: Float = 0
        var step = binHz
        vDSP_vramp(&start, &step, &freqs, 1, vDSP_Length(half + 1))
        self.binFrequencies = freqs
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    func analyze(frame: UnsafeBufferPointer<Float>) -> SpectralMetrics {
        let count = min(frame.count, frameLength)
        guard count > 0, let frameBase = frame.baseAddress else {
            return SpectralMetrics(
                centroidHz: nil,
                peakHz: nil,
                peakProminenceDB: nil,
                fricativeBandEnergyRatio: 0,
                lowBandEnergyRatio: 0,
                lowToMidFlatness: 1
            )
        }

        // Window and zero-pad into `windowedBuffer`
        vDSP_vmul(frameBase, 1, hannWindow, 1, &windowedBuffer, 1, vDSP_Length(count))
        if count < fftSize {
            windowedBuffer.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress?.advanced(by: count).initialize(repeating: 0, count: fftSize - count)
            }
        }

        let half = fftSize / 2

        // Pack real input into split complex and run real FFT
        realBuffer.withUnsafeMutableBufferPointer { realBuf in
            imagBuffer.withUnsafeMutableBufferPointer { imagBuf in
                var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                windowedBuffer.withUnsafeBufferPointer { srcBuf in
                    srcBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                // Compute squared magnitudes for bins 0..<half
                // Note: for vDSP_fft_zrip, split.realp[0] is DC and split.imagp[0] is Nyquist.
                let dc = split.realp[0]
                let nyq = split.imagp[0]
                vDSP_zvmags(&split, 1, &powerSpectrum, 1, vDSP_Length(half))
                powerSpectrum[0] = dc * dc
                powerSpectrum[half] = nyq * nyq
            }
        }

        let binHz = sampleRate / Double(fftSize)
        let highHz = min(10_000.0, sampleRate * 0.49)
        let midCapHz = min(6_000.0, highHz)

        func binIndex(for hz: Double) -> Int {
            min(max(Int((hz / binHz).rounded()), 1), half)
        }

        let b80 = binIndex(for: 80.0)
        let b1500 = binIndex(for: 1_500.0)
        let b2000 = binIndex(for: 2_000.0)
        let bMidCap = binIndex(for: midCapHz)
        let bHigh = binIndex(for: highHz)

        // Energy ratios
        var totalSpeechEnergy: Float = 0
        var fricBandEnergy: Float = 0
        var lowBandEnergy: Float = 0
        var lowToMidEnergy: Float = 0

        powerSpectrum.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress else { return }
            if bHigh >= b80 {
                vDSP_sve(base.advanced(by: b80), 1, &totalSpeechEnergy, vDSP_Length(bHigh - b80 + 1))
            }
            if bHigh >= b2000 {
                vDSP_sve(base.advanced(by: b2000), 1, &fricBandEnergy, vDSP_Length(bHigh - b2000 + 1))
            }
            if b2000 >= b80 {
                vDSP_sve(base.advanced(by: b80), 1, &lowBandEnergy, vDSP_Length(b2000 - b80 + 1))
            }
            if bMidCap >= b80 {
                vDSP_sve(base.advanced(by: b80), 1, &lowToMidEnergy, vDSP_Length(bMidCap - b80 + 1))
            }
        }

        let fricRatio = totalSpeechEnergy > 1e-12 ? Double(fricBandEnergy / totalSpeechEnergy) : 0.0
        let lowRatio = lowToMidEnergy > 1e-12 ? Double(lowBandEnergy / lowToMidEnergy) : 0.0

        // Spectral flatness in [80 Hz, 6 kHz] (helps distinguish pure tonal test signals from noise)
        var flatness = 1.0
        if bMidCap > b80 && lowToMidEnergy > 1e-12 {
            let countBins = bMidCap - b80 + 1
            let arithMean = Double(lowToMidEnergy) / Double(countBins)
            let floorVal = max(arithMean * 1e-7, 1e-18)
            var logSum = 0.0
            for k in b80...bMidCap {
                logSum += log(max(Double(powerSpectrum[k]), floorVal))
            }
            let geomMean = exp(logSum / Double(countBins))
            flatness = min(max(geomMean / arithMean, 0.0), 1.0)
        }

        guard bHigh > b2000, fricBandEnergy > 1e-12 else {
            return SpectralMetrics(
                centroidHz: nil,
                peakHz: nil,
                peakProminenceDB: nil,
                fricativeBandEnergyRatio: fricRatio,
                lowBandEnergyRatio: lowRatio,
                lowToMidFlatness: flatness
            )
        }

        // Spectral centroid in [2 kHz, highHz]
        let fricCount = bHigh - b2000 + 1
        var weightedSum: Float = 0
        powerSpectrum.withUnsafeBufferPointer { p in
            binFrequencies.withUnsafeBufferPointer { f in
                vDSP_dotpr(
                    p.baseAddress!.advanced(by: b2000),
                    1,
                    f.baseAddress!.advanced(by: b2000),
                    1,
                    &weightedSum,
                    vDSP_Length(fricCount)
                )
            }
        }
        let centroidHz = Double(weightedSum / fricBandEnergy)

        // Smooth power spectrum across ~400 Hz using a sliding-window sum (reduces single-frame noise variance).
        let smoothBins = max(3, Int((400.0 / binHz).rounded()) | 1)
        let smoothHalf = smoothBins / 2
        let sliceStart = max(1, b1500 - smoothHalf)
        let sliceEnd = min(half, bHigh + smoothHalf)
        let sliceCount = sliceEnd - sliceStart + 1

        var smoothed = [Float](repeating: 0, count: max(1, sliceCount - smoothBins + 1))
        if sliceCount >= smoothBins {
            powerSpectrum.withUnsafeBufferPointer { p in
                vDSP_vswsum(
                    p.baseAddress!.advanced(by: sliceStart),
                    1,
                    &smoothed,
                    1,
                    vDSP_Length(smoothed.count),
                    vDSP_Length(smoothBins)
                )
            }
            var invBins = 1.0 / Float(smoothBins)
            vDSP_vsmul(smoothed, 1, &invBins, &smoothed, 1, vDSP_Length(smoothed.count))
        } else {
            smoothed = Array(powerSpectrum[b1500...bHigh])
        }

        // Index mapping: smoothed[i] corresponds to FFT bin (sliceStart + smoothHalf + i).
        let firstSmoothedBin = sliceStart + smoothHalf

        // Find peak inside [2 kHz, highHz]
        let peakSearchStart = max(0, b2000 - firstSmoothedBin)
        let peakSearchEnd = min(smoothed.count - 1, bHigh - firstSmoothedBin)

        var bestIdx = peakSearchStart
        var bestVal: Float = -1
        if peakSearchStart <= peakSearchEnd {
            for i in peakSearchStart...peakSearchEnd {
                if smoothed[i] > bestVal {
                    bestVal = smoothed[i]
                    bestIdx = i
                }
            }
        }

        // Parabolic interpolation around smoothed peak bin for sub-bin accuracy
        var peakBinOffset = Double(bestIdx)
        if bestIdx > peakSearchStart && bestIdx < peakSearchEnd {
            let yL = Double(smoothed[bestIdx - 1])
            let y0 = Double(smoothed[bestIdx])
            let yR = Double(smoothed[bestIdx + 1])
            let denom = (yL - 2.0 * y0 + yR)
            if abs(denom) > 1e-18 {
                let delta = 0.5 * (yL - yR) / denom
                if delta.isFinite && abs(delta) <= 1.0 {
                    peakBinOffset += delta
                }
            }
        }
        let peakHz = (Double(firstSmoothedBin) + peakBinOffset) * binHz

        // Peak prominence in dB: peak smoothed power vs geometric mean smoothed power across [1.5 kHz, highHz].
        // Flat, diffuse noise (/θ/) gives ~1–4 dB; focused sibilants (/s/, /ʃ/) give ~10–30+ dB.
        let promStart = max(0, b1500 - firstSmoothedBin)
        let promEnd = min(smoothed.count - 1, bHigh - firstSmoothedBin)
        var prominenceDB: Double? = nil
        if promEnd >= promStart && bestVal > 1e-18 {
            let promCount = promEnd - promStart + 1
            // Floor at -45 dB below peak so deep numerical zeros don't produce infinite dB.
            let floorPower = Double(bestVal) * 3.162e-5
            var logSum = 0.0
            for i in promStart...promEnd {
                logSum += log(max(Double(smoothed[i]), floorPower))
            }
            let geomMean = exp(logSum / Double(promCount))
            if geomMean > 0 {
                prominenceDB = max(0.0, 10.0 * log10(Double(bestVal) / geomMean))
            }
        }

        return SpectralMetrics(
            centroidHz: centroidHz,
            peakHz: peakHz,
            peakProminenceDB: prominenceDB,
            fricativeBandEnergyRatio: fricRatio,
            lowBandEnergyRatio: lowRatio,
            lowToMidFlatness: flatness
        )
    }
}
