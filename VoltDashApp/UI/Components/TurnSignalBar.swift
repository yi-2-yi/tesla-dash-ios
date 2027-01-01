import SwiftUI
import VoltDashCore

/// Authentic Tesla-style geometric turn signal chevron arrow.
public struct TurnChevronShape: Shape {
    public let pointsLeft: Bool

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        if pointsLeft {
            path.move(to: CGPoint(x: 0, y: h * 0.5))
            path.addLine(to: CGPoint(x: w * 0.52, y: 0))
            path.addLine(to: CGPoint(x: w * 0.52, y: h * 0.28))
            path.addLine(to: CGPoint(x: w, y: h * 0.28))
            path.addLine(to: CGPoint(x: w, y: h * 0.72))
            path.addLine(to: CGPoint(x: w * 0.52, y: h * 0.72))
            path.addLine(to: CGPoint(x: w * 0.52, y: h))
            path.closeSubpath()
        } else {
            path.move(to: CGPoint(x: w, y: h * 0.5))
            path.addLine(to: CGPoint(x: w * 0.48, y: 0))
            path.addLine(to: CGPoint(x: w * 0.48, y: h * 0.28))
            path.addLine(to: CGPoint(x: 0, y: h * 0.28))
            path.addLine(to: CGPoint(x: 0, y: h * 0.72))
            path.addLine(to: CGPoint(x: w * 0.48, y: h * 0.72))
            path.addLine(to: CGPoint(x: w * 0.48, y: h))
            path.closeSubpath()
        }
        return path
    }
}

/// Top status rail featuring synchronized Left/Right turn signal arrows,
/// exterior lighting indicators (DRL / Low / High Beam / Autopilot / Brake),
/// outside temperature, clock, and the clickable Read-Only Security Shield pill.
public struct TurnSignalBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let snapshot: TelemetrySnapshot
    let blinkerOn: Bool
    let palette: VoltPalette
    let onTapSecurity: () -> Void
    let onTapConnect: () -> Void

    private var leftLit: Bool {
        snapshot.turnSignals.leftActive && (reduceMotion ? true : blinkerOn)
    }

    private var rightLit: Bool {
        snapshot.turnSignals.rightActive && (reduceMotion ? true : blinkerOn)
    }

    public var body: some View {
        HStack(spacing: 12) {
            // Left Turn Signal Indicator
            TurnChevronShape(pointsLeft: true)
                .fill(leftLit ? palette.signalGreen : palette.inkMuted.opacity(0.45))
                .frame(width: 28, height: 22)
                .scaleEffect(leftLit && !reduceMotion ? 1.06 : 1.0)
                .animation(VoltMotion.fast(reduceMotion: reduceMotion), value: leftLit)
                .accessibilityLabel(snapshot.turnSignals.leftActive ? "左转向灯开启" : "左转向灯关闭")

            // Lighting & Driver Assist Status Telltales (Strict Read-Only)
            HStack(spacing: 10) {
                if snapshot.assist.lowBeamOn {
                    Image(systemName: "headlight.low.beam.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.signalGreen)
                }
                if snapshot.assist.highBeamOn {
                    Image(systemName: "headlight.high.beam.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.precisionBlue)
                }
                if snapshot.assist.autopilotState != .unavailable {
                    Image(systemName: "steeringwheel")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(snapshot.assist.autopilotState.isEngaged ? palette.precisionBlue : palette.inkSecondary)
                }
                if snapshot.assist.brakePedalPressed {
                    Text("HOLD")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .foregroundStyle(palette.safetyRed)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(palette.safetyRed.opacity(0.14)))
                }
            }

            Spacer(minLength: 8)

            // Center Telemetry Source + Read-Only Shield Pill
            HStack(spacing: 8) {
                Button(action: onTapConnect) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(sourceColor)
                            .frame(width: 6, height: 6)
                        Text(snapshot.source.rawValue)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.inkPrimary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(palette.surfaceSubtle))
                }
                .buttonStyle(.plain)

                Button(action: onTapSecurity) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.signalGreen)
                        Text("只读锁定")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(palette.surfaceSubtle))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            // Ambient Temp & Clock
            HStack(spacing: 10) {
                if let temp = snapshot.outsideTempC {
                    Text("\(Int(round(temp)))°C")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkSecondary)
                }
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                }
            }

            // Right Turn Signal Indicator
            TurnChevronShape(pointsLeft: false)
                .fill(rightLit ? palette.signalGreen : palette.inkMuted.opacity(0.45))
                .frame(width: 28, height: 22)
                .scaleEffect(rightLit && !reduceMotion ? 1.06 : 1.0)
                .animation(VoltMotion.fast(reduceMotion: reduceMotion), value: rightLit)
                .accessibilityLabel(snapshot.turnSignals.rightActive ? "右转向灯开启" : "右转向灯关闭")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var sourceColor: Color {
        switch snapshot.source {
        case .dualFusion, .teslaBLE, .silentCAN: return palette.signalGreen
        case .simulator: return palette.precisionBlue
        }
    }
}
