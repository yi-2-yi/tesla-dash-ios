import SwiftUI
import VoltDashCore

/// Primary Tesla-style instrument readout:
/// - Giant `tabular-nums` speedometer with tight display tracking
/// - Crisp `P R N D` shift strip
/// - Speed limit sign badge (with calm crimson border if exceeding limit)
/// - Iconic Tesla bidirectional Power / Regen horizontal hairline bar
public struct SpeedPowerCluster: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let snapshot: TelemetrySnapshot
    let speedUnit: SpeedUnit
    let palette: VoltPalette
    let compact: Bool

    private var displayedSpeed: Int {
        Int(round(speedUnit.convert(fromKph: snapshot.speedKph)))
    }

    private var displayedLimit: Int? {
        guard let lim = snapshot.assist.speedLimitKph else { return nil }
        return Int(round(speedUnit.convert(fromKph: Double(lim))))
    }

    private var isOverSpeed: Bool {
        guard let lim = displayedLimit else { return false }
        return displayedSpeed > lim + 5
    }

    public var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            // Top Row: PRND Rail + Speed Limit Sign
            HStack(alignment: .center) {
                HStack(spacing: compact ? 10 : 14) {
                    ForEach([ShiftGear.park, .reverse, .neutral, .drive], id: \.self) { gear in
                        let isActive = snapshot.gear == gear
                        Text(gear.rawValue)
                            .font(.system(size: compact ? 14 : 16, weight: isActive ? .bold : .medium))
                            .foregroundStyle(isActive ? palette.inkPrimary : palette.inkMuted)
                            .animation(VoltMotion.moderate(reduceMotion: reduceMotion), value: snapshot.gear)
                    }
                }

                Spacer()

                if let limit = displayedLimit {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(palette.surfacePrimary)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(isOverSpeed ? palette.safetyRed : palette.inkSecondary.opacity(0.6), lineWidth: 2)
                            )
                        VStack(spacing: -2) {
                            Text("MAX")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(palette.inkSecondary)
                            Text("\(limit)")
                                .font(.system(size: 14, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(isOverSpeed ? palette.safetyRed : palette.inkPrimary)
                        }
                    }
                    .frame(width: 38, height: 42)
                }
            }

            // Giant Hero Speed Readout
            VStack(spacing: 2) {
                Text("\(displayedSpeed)")
                    .font(.system(size: compact ? 74 : 108, weight: .medium, design: .rounded))
                    .tracking(-3.2)
                    .monospacedDigit()
                    .foregroundStyle(isOverSpeed ? palette.safetyRed : palette.inkPrimary)
                    .contentTransition(.numericText(value: Double(displayedSpeed)))
                    .animation(VoltMotion.fast(reduceMotion: reduceMotion), value: displayedSpeed)

                Text(speedUnit.rawValue.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(palette.inkSecondary)
            }

            // Tesla Bidirectional Power / Regen Bar (-65 kW ← 0 → +220 kW)
            VStack(spacing: 5) {
                GeometryReader { geo in
                    let midX = geo.size.width * 0.32 // Tesla proportions: 32% left regen, 68% right discharge
                    let regenFraction = min(1.0, max(0.0, -snapshot.powerKw / 65.0))
                    let driveFraction = min(1.0, max(0.0, snapshot.powerKw / 220.0))

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.surfaceSubtle)
                            .frame(height: 5)

                        // Regen fill (left of zero mark, signal green)
                        if regenFraction > 0.01 {
                            let w = midX * regenFraction
                            Capsule()
                                .fill(palette.signalGreen)
                                .frame(width: max(4, w), height: 5)
                                .offset(x: midX - max(4, w))
                        }

                        // Acceleration / Discharge fill (right of zero mark, neutral ink or kinetic amber at peak)
                        if driveFraction > 0.01 {
                            let w = (geo.size.width - midX) * driveFraction
                            Capsule()
                                .fill(driveFraction > 0.72 ? palette.kineticAmber : palette.inkPrimary)
                                .frame(width: max(4, w), height: 5)
                                .offset(x: midX)
                        }

                        // Zero reference hairline
                        Rectangle()
                            .fill(palette.inkSecondary.opacity(0.6))
                            .frame(width: 1.5, height: 9)
                            .offset(x: midX - 0.75)
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                    .animation(VoltMotion.fast(reduceMotion: reduceMotion), value: snapshot.powerKw)
                }
                .frame(height: 10)

                HStack {
                    Text(snapshot.powerKw < -1 ? String(format: "回收 %.0f kW", abs(snapshot.powerKw)) : "REGEN")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(snapshot.powerKw < -1 ? palette.signalGreen : palette.inkMuted)
                    Spacer()
                    Text(snapshot.powerKw >= 0 ? String(format: "%.0f kW", snapshot.powerKw) : "0 kW")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkSecondary)
                }
            }
        }
    }
}
