import SwiftUI
import VoltDashCore

/// Transparent Read-Only Security Verifier & Display Preferences Sheet.
/// Proves to the owner that zero vehicle-control or center-console write commands exist or were ever transmitted.
public struct ReadOnlyAuditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var coordinator: DashboardCoordinator
    let palette: VoltPalette

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 4-Layer Guarantee Summary
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(palette.signalGreen)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("四重物理与协议级只读保护已启用")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text("无法更改中控设置、空调、锁车、车窗、媒体或任何车控指令")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.inkSecondary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            guardRow("1. 车端密钥角色隔离", detail: "配对强制锁死 ROLE_VEHICLE_MONITOR (5)，车机底层拒绝写指令")
                            guardRow("2. 编译期零控车代码", detail: "源码中完全移除 RKEAction / ClosureMove / HVAC / Media 写协议")
                            guardRow("3. 传输层只读防火墙", detail: "所有 BLE 与 CAN 字节流经 ReadOnlyFirewall 白名单校验")
                            guardRow("4. CAN 硬件静默监听", detail: "OBD 模块强制 ATCSM0 只听模式，物理禁止向总线发送帧")
                        }
                    }
                    .padding(16)
                    .voltCard(palette, radius: 18)

                    // Live Packet Audit Counters
                    HStack(spacing: 12) {
                        auditCounter(
                            title: "已放行只读帧",
                            value: "\(coordinator.firewall.allowedReadCount)",
                            color: palette.signalGreen
                        )
                        auditCounter(
                            title: "拦截写/控车尝试",
                            value: "\(coordinator.firewall.blockedWriteCount)",
                            color: coordinator.firewall.blockedWriteCount == 0 ? palette.inkPrimary : palette.safetyRed
                        )
                    }

                    // Display Units & Theme Preferences (Local UI Only)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("仪表显示偏好（仅作用于本机界面）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)

                        HStack {
                            Text("车速单位")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                            Picker("车速单位", selection: $coordinator.speedUnit) {
                                ForEach(SpeedUnit.allCases, id: \.self) { u in
                                    Text(u.rawValue).tag(u)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 160)
                        }

                        HStack {
                            Text("胎压单位")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                            Picker("胎压单位", selection: $coordinator.pressureUnit) {
                                ForEach(PressureUnit.allCases, id: \.self) { u in
                                    Text(u.rawValue).tag(u)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 160)
                        }

                        HStack {
                            Text("外观模式")
                                .font(.system(size: 14))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                            Picker("外观", selection: $coordinator.themePreference) {
                                ForEach(ThemePreference.allCases) { t in
                                    Text(t.rawValue).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 210)
                        }
                    }
                    .padding(16)
                    .voltCard(palette, radius: 18)

                    // Recent Firewall Audit Events
                    let events = coordinator.firewall.recentEvents
                    if !events.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("最近防火墙审计记录")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)

                            ForEach(events.prefix(12)) { event in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(event.allowed ? palette.signalGreen : palette.safetyRed)
                                        .frame(width: 6, height: 6)
                                    Text(event.detail)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(palette.inkSecondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(event.timestamp, format: .dateTime.hour().minute().second())
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                        }
                        .padding(16)
                        .voltCard(palette, radius: 18)
                    }
                }
                .padding(18)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("只读安全审计与设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func guardRow(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)
        }
    }

    private func auditCounter(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .voltCard(palette, radius: 16)
    }
}
