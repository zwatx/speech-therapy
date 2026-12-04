import Accelerate
import Foundation

/// Anti-aliased windowed-sinc FIR low-pass filter + vDSP linear resampler.
///
/// Used to downsample high-rate audio (e.g., 16 / 44.1 / 48 kHz) to a canonical
/// vocal-tract LPC rate (e.g., 12 kHz) with consistent passband across input sample rates.
struct AntiAliasedResampler {
    let inputSampleRate: Double
    let outputSampleRate: Double

    private let filterTaps: [Float]
    private let halfLength: Int
    private let ratio: Double

    init(inputSampleRate: Double, outputSampleRate: Double) {
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.ratio = inputSampleRate / outputSampleRate

        if inputSampleRate <= outputSampleRate * 1.001 {
            self.filterTaps = []
            self.halfLength = 0
            return
        }

        // Design a linear-phase Hamming-windowed sinc low-pass filter with cutoff
        // just below output Nyquist (0.45 * outputSampleRate) and ~1.4 kHz transition width.
        let cutoffHz = 0.455 * outputSampleRate
        let normalizedCutoff = cutoffHz / inputSampleRate // cycles per input sample
        let transitionWidthHz = max(1_200.0, outputSampleRate * 0.11)
        let rawTaps = Int((3.6 * inputSampleRate / transitionWidthHz).rounded())
        let clampedOddTaps = min(max(rawTaps | 1, 33), 129)
        let half = clampedOddTaps / 2
        self.halfLength = half

        var taps = [Double](repeating: 0.0, count: clampedOddTaps)
        var sum = 0.0
        let twoPi = 2.0 * Double.pi
        for i in 0..<clampedOddTaps {
            let n = Double(i - half)
            let sinc: Double
            if i == half {
                sinc = 2.0 * normalizedCutoff
            } else {
                sinc = sin(twoPi * normalizedCutoff * n) / (Double.pi * n)
            }
            // Hamming window
            let w = 0.54 - 0.46 * cos(twoPi * Double(i) / Double(clampedOddTaps - 1))
            let val = sinc * w
            taps[i] = val
            sum += val
        }

        let invSum = sum > 0 ? (1.0 / sum) : 1.0
        self.filterTaps = taps.map { Float($0 * invSum) }
    }

    var needsResampling: Bool {
        !filterTaps.isEmpty
    }

    /// Downsamples `input` into a frame at `outputSampleRate` using `vDSP_conv` and `vDSP_vlint`.
    func resample(_ input: UnsafeBufferPointer<Float>) -> [Float] {
        let inputCount = input.count
        guard inputCount > 0 else { return [] }
        guard needsResampling else {
            return Array(input)
        }

        // Edge-pad input by `halfLength` on both sides so zero-phase FIR output keeps length `inputCount`.
        let paddedCount = inputCount + 2 * halfLength
        var padded = [Float](repeating: 0, count: paddedCount)
        let firstVal = input[0]
        let lastVal = input[inputCount - 1]
        for i in 0..<halfLength {
            padded[i] = firstVal
            padded[halfLength + inputCount + i] = lastVal
        }
        padded.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress, let srcBase = input.baseAddress else { return }
            dstBase.advanced(by: halfLength).update(from: srcBase, count: inputCount)
        }

        // Apply symmetric FIR filter via vDSP_conv.
        var filtered = [Float](repeating: 0, count: inputCount)
        vDSP_conv(
            padded,
            1,
            filterTaps,
            1,
            &filtered,
            1,
            vDSP_Length(inputCount),
            vDSP_Length(filterTaps.count)
        )

        // Compute fractional sample positions and linearly interpolate via vDSP_vlint.
        let outputCount = max(1, Int((Double(inputCount) / ratio).rounded(.down)))
        var control = [Float](repeating: 0, count: outputCount)
        let maxIndex = Float(max(0, inputCount - 1))
        var start: Float = 0
        var step = Float(ratio)
        vDSP_vramp(&start, &step, &control, 1, vDSP_Length(outputCount))
        // Clamp final index strictly within [0, inputCount - 1] for vDSP_vlint safety.
        var minBound: Float = 0
        var maxBound = max(0, maxIndex - 1e-4)
        vDSP_vclip(control, 1, &minBound, &maxBound, &control, 1, vDSP_Length(outputCount))

        var output = [Float](repeating: 0, count: outputCount)
        vDSP_vlint(
            filtered,
            control,
            1,
            &output,
            1,
            vDSP_Length(outputCount),
            vDSP_Length(inputCount)
        )
        return output
    }
}
