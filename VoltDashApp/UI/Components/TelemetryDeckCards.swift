import SwiftUI
import VoltDashCore

/// Battery & Range Telemetry Card (Opaque Content Layer, Zero Nested Boxes).
public struct BatteryRangeCard: View {
    let battery: BatteryTelemetry
    let speedUnit: SpeedUnit
    let palette: VoltPalette

    private var socInt: Int {
        Int(round(battery.socPercent))
    }

    private var barColor: Color {
        if battery.isCharging { return palette.signalGreen }
        if socInt <= 10 { return palette.safetyRed }
        if socInt <= 20 { return palette.kineticAmber }
        return palette.signalGreen
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 6) {
                    Image(systemName: battery.isCharging ? "bolt.fill" : "battery.100percent")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(barColor)
                    Text("\(socInt)%")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .tracking(-0.8)
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                }

                Spacer()

                Text("\(Int(round(speedUnit.convertDistance(fromKm: battery.ratedRangeKm)))) \(speedUnit.distanceLabel)")
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.inkSecondary)
            }

            // Crisp Tesla Battery Capsule Bar
            GeometryReader { geo in
                let fillW = max(6, geo.size.width * CGFloat(min(100, max(0, battery.socPercent)) / 100.0))
                let limitX = geo.size.width * CGFloat(min(100, max(0, Double(battery.chargeLimitPercent))) / 100.0)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.surfaceSubtle)
                        .frame(height: 9)

                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(barColor)
                        .frame(width: fillW, height: 9)

                    // Subtle Charge Limit Tick
                    Rectangle()
                        .fill(palette.inkPrimary.opacity(0.45))
                        .frame(width: 1.5, height: 13)
                        .offset(x: min(geo.size.width - 2, max(0, limitX - 0.75)))
                }
            }
            .frame(height: 13)

            if battery.isCharging {
                HStack {
                    Text(battery.isSupercharging ? "超级充电" : "充电中")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.signalGreen)
                    Spacer()
                    Text("\(Int(round(battery.chargerPowerKw))) kW")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                    if let mins = battery.minutesToChargeLimit {
                        Text("· 剩余 \(mins) 分钟")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.inkSecondary)
                    }
                }
            } else if let remKwh = battery.nominalRemainingKwh, let fullKwh = battery.fullPackKwh, fullKwh > 0 {
                HStack {
                    Text(String(format: "%.1f / %.1f kWh", remKwh, fullKwh))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                    Text("充电上限 \(battery.chargeLimitPercent)%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkMuted)
                }
            }
        }
        .padding(16)
        .voltCard(palette, radius: 18)
    }
}

/// Synced Navigation Summary Card (Read-Only from Tesla BLE DriveState) with 1-Tap Full-Screen Map launch.
public struct SyncedNavigationCard: View {
    let nav: NavigationTelemetry
    let speedUnit: SpeedUnit
    let palette: VoltPalette
    let onOpenFullMap: () -> Void

    public var body: some View {
        Button(action: onOpenFullMap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: nav.isActive ? "location.north.line.fill" : "map")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.precisionBlue)

                    Text(nav.isActive ? nav.destinationName : "未设置车机导航")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }

                if nav.isActive {
                    HStack(spacing: 16) {
                        metricColumn(
                            value: "\(Int(round(nav.minutesToArrival))) min",
                            label: "预计到达",
                            highlight: palette.inkPrimary
                        )

                        metricColumn(
                            value: String(format: "%.1f %@", speedUnit.convertDistance(fromKm: nav.kmToArrival), speedUnit.distanceLabel),
                            label: "剩余距离",
                            highlight: palette.inkSecondary
                        )

                        if let arrivalSoc = nav.arrivalEnergyPercent {
                            metricColumn(
                                value: "\(Int(round(arrivalSoc)))%",
                                label: "到达电量",
                                highlight: arrivalSoc < 15 ? palette.kineticAmber : palette.signalGreen
                            )
                        }
                    }
                } else {
                    Text("轻点进入全屏 3D 驾驶地图视图")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .voltCard(palette, radius: 18)
        }
        .buttonStyle(.plain)
    }

    private func metricColumn(value: String, label: String, highlight: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(highlight)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
        }
    }
}

/// 4-Wheel TPMS Tire Pressure Card (Read-Only from Tesla BLE TirePressureState).
public struct TirePressureCard: View {
    let tires: TirePressureTelemetry
    let unit: PressureUnit
    let palette: VoltPalette

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("胎压监测")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(unit.rawValue)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    wheelReading("左前", bar: tires.frontLeftBar, warn: tires.warningFL)
                    wheelReading("左后", bar: tires.rearLeftBar, warn: tires.warningRL)
                }
                Spacer()
                // Minimal geometric chassis indicator
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.inkMuted, lineWidth: 1.5)
                    .frame(width: 26, height: 50)
                Spacer()
                VStack(alignment: .trailing, spacing: 12) {
                    wheelReading("右前", bar: tires.frontRightBar, warn: tires.warningFR)
                    wheelReading("右后", bar: tires.rearRightBar, warn: tires.warningRR)
                }
            }
        }
        .padding(16)
        .voltCard(palette, radius: 18)
    }

    private func wheelReading(_ label: String, bar: Double?, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(unit.format(bar: bar))
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(warn ? palette.kineticAmber : palette.inkPrimary)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
        }
    }
}

/// Strictly Read-Only Now Playing Media Display (Zero Playback/Volume Controls).
public struct ReadOnlyMediaCard: View {
    let media: ReadOnlyMediaInfo
    let palette: VoltPalette

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: media.isPlaying ? "waveform" : "music.note")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(media.isPlaying ? palette.precisionBlue : palette.inkMuted)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.surfaceSubtle))

            VStack(alignment: .leading, spacing: 2) {
                Text(media.title.isEmpty ? "无播放媒体" : media.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Text(media.artist.isEmpty ? "只读同步展示" : media.artist)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            Text("只读")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(palette.surfaceSubtle))
        }
        .padding(14)
        .voltCard(palette, radius: 18)
    }
}
