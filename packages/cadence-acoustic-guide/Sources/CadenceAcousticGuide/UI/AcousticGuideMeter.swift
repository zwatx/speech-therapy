import SwiftUI

/// Kid-readable cue strings and VoiceOver descriptions for `AcousticGuideMeter`.
///
/// All copy is framed strictly as a live acoustic practice guide — never as a
/// correctness judgment, score, or diagnosis.
public enum AcousticGuideCopy {
    /// Short, kid-readable directional cue displayed alongside the live meter.
    public static func cue(
        for sound: TargetSound,
        state: GuideState,
        normalizedPosition: Double?,
        targetBand: ClosedRange<Double>
    ) -> String {
        switch state {
        case .notVoicedOrSilent:
            switch sound {
            case .r: return "Say the sound…"
            case .s: return "Try a steady hiss…"
            case .sh: return "Try a soft shh…"
            case .th: return "Gentle air…"
            }

        case .inZone:
            return "There!"

        case .towardTarget(let direction):
            let distance = distanceToTarget(position: normalizedPosition, targetBand: targetBand)
            let isClose = distance < 0.14

            switch (sound, direction) {
            case (.r, .lower):
                return isClose ? "Lower… almost there!" : "Lower… lower…"
            case (.r, .higher):
                return "A little higher…"
            case (.s, .higher):
                return isClose ? "Higher… almost there!" : "Higher hiss…"
            case (.s, .lower):
                return "A little lower…"
            case (.s, .moreFocused):
                return "Sharper hiss…"
            case (.sh, .lower):
                return isClose ? "Lower… almost there!" : "Lower shh…"
            case (.sh, .higher):
                return isClose ? "Higher… almost there!" : "Higher shh…"
            case (.sh, .moreFocused):
                return "More hush…"
            case (.th, .softer):
                return isClose ? "Softer… almost there!" : "Softer air…"
            case (_, .lower):
                return "Lower…"
            case (_, .higher):
                return "Higher…"
            case (_, .moreFocused):
                return "More focus…"
            case (_, .softer):
                return "Softer…"
            }
        }
    }

    /// Low and high endpoint axis labels (sentence case, never all-caps).
    public static func endpointLabels(for sound: TargetSound) -> (leading: String, trailing: String) {
        switch sound {
        case .r, .s, .sh:
            return ("Lower", "Higher")
        case .th:
            return ("Soft", "Sharp")
        }
    }

    /// Meaningful VoiceOver value string summarizing the live acoustic reading.
    public static func accessibilityValue(
        for sound: TargetSound,
        state: GuideState,
        primaryMetricValue: Double?,
        primaryMetricUnit: String
    ) -> String {
        let stateDescription: String
        switch state {
        case .notVoicedOrSilent:
            return "Waiting for sound"
        case .inZone:
            stateDescription = "In the target band"
        case .towardTarget(.lower):
            stateDescription = "Move lower toward the target band"
        case .towardTarget(.higher):
            stateDescription = "Move higher toward the target band"
        case .towardTarget(.moreFocused):
            stateDescription = "Try a sharper, more focused hiss"
        case .towardTarget(.softer):
            stateDescription = "Try softer, gentler air"
        }

        guard let value = primaryMetricValue, value.isFinite else {
            return stateDescription
        }
        if primaryMetricUnit == "Hz" {
            let roundedHz = Int((value / 10.0).rounded() * 10.0)
            return "\(stateDescription), \(roundedHz) hertz"
        } else if primaryMetricUnit == "dB" {
            let roundedDB = String(format: "%.1f", value)
            return "\(stateDescription), \(roundedDB) decibels"
        }
        return stateDescription
    }

    private static func distanceToTarget(position: Double?, targetBand: ClosedRange<Double>) -> Double {
        guard let position else { return 1.0 }
        if position < targetBand.lowerBound {
            return targetBand.lowerBound - position
        }
        if position > targetBand.upperBound {
            return position - targetBand.upperBound
        }
        return 0.0
    }
}

/// Compact, calm, paper-and-ink horizontal acoustic practice meter ("Your sound").
///
/// Designed to sit directly on the host screen's paper background with no card container,
/// no purple, and no all-caps labels. Supports Dynamic Type, VoiceOver, light/dark mode,
/// and Reduced Motion.
public struct AcousticGuideMeter: View {
    public let targetSound: TargetSound
    public let state: GuideState
    public let normalizedPosition: Double?
    public let targetBand: ClosedRange<Double>
    public let primaryMetricValue: Double?
    public let primaryMetricUnit: String
    public let showsNumericReadout: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Initializes the meter directly from the latest `AcousticFrame` emitted by `AcousticGuideAnalyzer`.
    public init(
        targetSound: TargetSound,
        frame: AcousticFrame?,
        defaultTargetBand: ClosedRange<Double>? = nil,
        showsNumericReadout: Bool = false
    ) {
        self.targetSound = targetSound
        self.state = frame?.state ?? .notVoicedOrSilent
        self.normalizedPosition = frame?.normalizedPosition
        self.targetBand = frame?.targetBand
            ?? defaultTargetBand
            ?? AcousticThresholds.default.normalizedTargetBand(
                for: targetSound,
                childAge: 8.0,
                calibration: nil
            )
        self.primaryMetricValue = frame?.primaryMetricValue
        self.primaryMetricUnit = frame?.primaryMetricUnit ?? (targetSound == .th ? "dB" : "Hz")
        self.showsNumericReadout = showsNumericReadout
    }

    /// Initializes the meter from explicit acoustic guide values (useful for previews and custom bindings).
    public init(
        targetSound: TargetSound,
        state: GuideState,
        normalizedPosition: Double?,
        targetBand: ClosedRange<Double>,
        primaryMetricValue: Double? = nil,
        primaryMetricUnit: String = "Hz",
        showsNumericReadout: Bool = false
    ) {
        self.targetSound = targetSound
        self.state = state
        self.normalizedPosition = normalizedPosition
        self.targetBand = targetBand
        self.primaryMetricValue = primaryMetricValue
        self.primaryMetricUnit = primaryMetricUnit
        self.showsNumericReadout = showsNumericReadout
    }

    private var palette: AcousticGuidePalette {
        AcousticGuidePalette(colorScheme: colorScheme)
    }

    private var cueText: String {
        AcousticGuideCopy.cue(
            for: targetSound,
            state: state,
            normalizedPosition: normalizedPosition,
            targetBand: targetBand
        )
    }

    private var cueColor: Color {
        switch state {
        case .inZone:
            return palette.target
        case .towardTarget:
            return palette.accent
        case .notVoicedOrSilent:
            return palette.muted
        }
    }

    private var markerColor: Color {
        state == .inZone ? palette.target : palette.accent
    }

    private var clampedPosition: Double? {
        guard state != .notVoicedOrSilent, let pos = normalizedPosition, pos.isFinite else {
            return nil
        }
        return min(max(pos, 0.0), 1.0)
    }

    private var formattedReadout: String? {
        guard showsNumericReadout, state != .notVoicedOrSilent, let value = primaryMetricValue, value.isFinite else {
            return nil
        }
        if primaryMetricUnit == "Hz" {
            let hz = Int((value / 10.0).rounded() * 10.0)
            return "\(hz) Hz"
        }
        return String(format: "%.1f %@", value, primaryMetricUnit)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            meterTrack
            footerRow
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your sound guide for \(targetSound.accessibilityName)")
        .accessibilityValue(
            AcousticGuideCopy.accessibilityValue(
                for: targetSound,
                state: state,
                primaryMetricValue: primaryMetricValue,
                primaryMetricUnit: primaryMetricUnit
            )
        )
        .accessibilityHint("Practice guide measured from your voice")
    }

    @ViewBuilder
    private var headerRow: some View {
        let titleGroup = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(targetSound.displayName)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("Your sound")
                .font(.subheadline)
                .foregroundStyle(palette.muted)
        }

        let cueLabel = Text(cueText)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(cueColor)
            .contentTransition(.identity)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                titleGroup
                cueLabel
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                titleGroup
                Spacer(minLength: 8)
                cueLabel
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var meterTrack: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let trackHeight: CGFloat = 10
            let markerSize: CGFloat = 18
            let lo = min(max(targetBand.lowerBound, 0.0), 1.0)
            let hi = min(max(targetBand.upperBound, lo), 1.0)
            let bandX = CGFloat(lo) * width
            let bandWidth = max(12, CGFloat(hi - lo) * width)

            ZStack(alignment: .leading) {
                // Base track
                Capsule()
                    .fill(palette.track)
                    .frame(height: trackHeight)

                // Green target band
                Capsule()
                    .fill(palette.targetBandFill)
                    .overlay(
                        Capsule()
                            .strokeBorder(palette.target, lineWidth: 1.5)
                    )
                    .frame(width: min(bandWidth, width - bandX), height: trackHeight + 2)
                    .offset(x: bandX)

                // Moving marker (hidden calmly while silent / unvoiced)
                if let pos = clampedPosition {
                    let usableWidth = max(0, width - markerSize)
                    let markerX = CGFloat(pos) * usableWidth

                    Circle()
                        .fill(markerColor)
                        .overlay(
                            Circle()
                                .strokeBorder(palette.paper, lineWidth: 2)
                        )
                        .frame(width: markerSize, height: markerSize)
                        .offset(x: markerX)
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 0.08),
                            value: pos
                        )
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 0.12),
                            value: state
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: 22)
    }

    private var footerRow: some View {
        let labels = AcousticGuideCopy.endpointLabels(for: targetSound)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(labels.leading)
                .font(.caption)
                .foregroundStyle(palette.muted)
            Spacer(minLength: 4)
            if let readout = formattedReadout {
                Text(readout)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 4)
            }
            Text(labels.trailing)
                .font(.caption)
                .foregroundStyle(palette.muted)
        }
    }
}

// MARK: - Previews

#Preview("Light — /r/ states") {
    VStack(spacing: 28) {
        AcousticGuideMeter(
            targetSound: .r,
            state: .notVoicedOrSilent,
            normalizedPosition: nil,
            targetBand: 0.0...0.49
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .r,
            state: .towardTarget(.lower),
            normalizedPosition: 0.74,
            targetBand: 0.0...0.49,
            primaryMetricValue: 3_320,
            showsNumericReadout: true
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .r,
            state: .towardTarget(.lower),
            normalizedPosition: 0.56,
            targetBand: 0.0...0.49,
            primaryMetricValue: 2_850,
            showsNumericReadout: true
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .r,
            state: .inZone,
            normalizedPosition: 0.30,
            targetBand: 0.0...0.49,
            primaryMetricValue: 2_180,
            showsNumericReadout: true
        )
    }
    .padding(24)
    .background(AcousticGuidePalette(colorScheme: .light).paper)
    .preferredColorScheme(.light)
}

#Preview("Dark — /s/, /sh/, /th/") {
    VStack(spacing: 28) {
        AcousticGuideMeter(
            targetSound: .s,
            state: .inZone,
            normalizedPosition: 0.68,
            targetBand: 0.50...0.88,
            primaryMetricValue: 7_440,
            showsNumericReadout: true
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .s,
            state: .towardTarget(.moreFocused),
            normalizedPosition: 0.28,
            targetBand: 0.50...0.88,
            primaryMetricValue: 6_100
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .sh,
            state: .towardTarget(.lower),
            normalizedPosition: 0.66,
            targetBand: 0.125...0.375,
            primaryMetricValue: 7_280
        )
        Divider()
        AcousticGuideMeter(
            targetSound: .th,
            state: .inZone,
            normalizedPosition: 0.16,
            targetBand: 0.0...0.34,
            primaryMetricValue: 2.6,
            primaryMetricUnit: "dB",
            showsNumericReadout: true
        )
    }
    .padding(24)
    .background(AcousticGuidePalette(colorScheme: .dark).paper)
    .preferredColorScheme(.dark)
}

#Preview("Accessibility Dynamic Type") {
    AcousticGuideMeter(
        targetSound: .r,
        state: .towardTarget(.lower),
        normalizedPosition: 0.58,
        targetBand: 0.0...0.49,
        primaryMetricValue: 2_900
    )
    .padding(24)
    .background(AcousticGuidePalette(colorScheme: .light).paper)
    .environment(\.dynamicTypeSize, .accessibility3)
}
