import SwiftUI
import VoltDashCore

/// Clean 3-zone connection configurator for:
/// 1. Zero-Hardware Tesla BLE Read-Only Key (`ROLE_VEHICLE_MONITOR = 5`)
/// 2. Optional Hardware Listen-Only CAN/OBD-II BLE Dongle (`ATCSM0`) for millisecond turn signals & blind-spot
/// 3. Built-in Driving Simulator toggle for testing away from the car.
public struct ConnectionPairingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var coordinator: DashboardCoordinator
    let palette: VoltPalette

    @State private var activeTab = 0

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Segmented Channel Selector
                    Picker("通道", selection: $activeTab) {
                        Text("Tesla BLE 只读").tag(0)
                        Text("CAN 静默转向灯").tag(1)
                        Text("驾驶模拟器").tag(2)
                    }
                    .pickerStyle(.segmented)

                    if activeTab == 0 {
                        teslaBleSection
                    } else if activeTab == 1 {
                        silentCanSection
                    } else {
                        simulatorSection
                    }
                }
                .padding(18)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("连接车辆（纯只读）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: - Tab 0: Zero-Hardware Tesla BLE (ROLE_VEHICLE_MONITOR)

    private var teslaBleSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(palette.signalGreen)
                    Text("只读监控角色 (ROLE_VEHICLE_MONITOR = 5)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                Text("无需任何外接硬件即可读取车速、档位、功率、电量、导航目的地/ETA、胎压与车门状态。配对时强制向车机申请「只读监控」角色，车机底层本身也会拒绝任何解锁/控车/改中控指令。")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkSecondary)
                    .lineSpacing(3)
            }
            .padding(16)
            .voltCard(palette, radius: 16)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("17 位车辆 VIN 码")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    let vinLen = coordinator.savedVIN.trimmingCharacters(in: .whitespacesAndNewlines).count
                    Text("\(vinLen) / 17")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(vinLen == 17 ? palette.signalGreen : palette.inkMuted)
                }

                TextField("例如 LRWYGCFS0PC123456", text: $coordinator.savedVIN)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.surfaceSubtle))

                if !coordinator.expectedBleLocalName.isEmpty {
                    Text("目标车辆蓝牙名：\(coordinator.expectedBleLocalName)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.precisionBlue)
                }

                HStack(spacing: 8) {
                    if coordinator.blePhase == .scanning || coordinator.blePhase == .connecting || coordinator.blePhase == .handshaking {
                        ProgressView()
                            .scaleEffect(0.75)
                    }
                    Text(coordinator.blePhase.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }

                if coordinator.blePhase == .scanning {
                    Text("已扫描附近蓝牙设备 \(coordinator.bleNearbyDeviceCount) 台 · 识别 Tesla \(coordinator.discoveredTeslas.count) 台")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkMuted)
                }

                HStack(spacing: 10) {
                    Button {
                        coordinator.bleManager.startScanning(vin: coordinator.savedVIN)
                    } label: {
                        Label(coordinator.blePhase == .scanning ? "重新扫描" : "扫描车辆蓝牙", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.precisionBlue))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    if coordinator.blePeripheralConnected {
                        Button {
                            coordinator.bleManager.disconnect()
                        } label: {
                            Text("断开")
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.surfaceSubtle))
                                .foregroundStyle(palette.inkPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Clear NFC Read-Only Key Pairing controls once BLE connected
                if coordinator.blePeripheralConnected && coordinator.blePhase != .streaming {
                    VStack(spacing: 8) {
                        Button {
                            coordinator.bleManager.sendReadOnlyKeyPairingRequest()
                        } label: {
                            Label("发送只读配对请求（刷实体 NFC 钥匙卡）", systemImage: "wave.3.right")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.signalGreen))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            coordinator.bleManager.startReadOnlySessionHandshake()
                        } label: {
                            Text("我已刷卡确认，立即验证连接")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.surfaceSubtle))
                                .foregroundStyle(palette.inkPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(16)
            .voltCard(palette, radius: 16)

            if !coordinator.discoveredTeslas.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("发现附近 Tesla 蓝牙（点击连接）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)

                    ForEach(coordinator.discoveredTeslas) { item in
                        Button {
                            coordinator.bleManager.connect(peripheralID: item.id, vin: coordinator.savedVIN)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.name)
                                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(palette.inkPrimary)
                                        if item.matchesVIN {
                                            Text("匹配 VIN")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(palette.signalGreen)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(palette.signalGreen.opacity(0.16)))
                                        }
                                        if item.alreadySystemConnected {
                                            Text("系统已连")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(palette.precisionBlue)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(palette.precisionBlue.opacity(0.16)))
                                        }
                                    }
                                    Text(item.alreadySystemConnected ? "已由 iOS 蓝牙连接（可直接复用）" : "信号 \(item.rssi) dBm")
                                        .font(.system(size: 12))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.inkSecondary)
                                }
                                Spacer()
                                Text("连接")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.precisionBlue)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(palette.precisionBlue.opacity(0.14)))
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
                .voltCard(palette, radius: 16)
            }
        }
    }

    // MARK: - Tab 1: Hardware Listen-Only CAN/OBD-II Dongle

    private var silentCanSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "ear.badge.checkmark")
                        .foregroundStyle(palette.signalGreen)
                    Text("ATCSM0 硬件只听模式（零总线写入）")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                Text("Tesla 原厂 BLE 协议不下发转向灯与盲区信号。接入 OBDLink CX / MX+ 或 vLinker MC+ 等蓝牙诊断头后，App 自动下发 ATCSM0 硬件静默监听指令，物理层面绝不向 CAN 总线发送任何帧，以 60Hz+ 实时同步左右转向灯 (0x3F5)、盲区预警与 AP 状态 (0x399)。")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkSecondary)
                    .lineSpacing(3)
            }
            .padding(16)
            .voltCard(palette, radius: 16)

            VStack(alignment: .leading, spacing: 12) {
                Text("当前状态：\(coordinator.canPhase.label)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)

                Button {
                    coordinator.canManager.startScanning()
                } label: {
                    Label("扫描只读 CAN/OBD 蓝牙模块", systemImage: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.precisionBlue))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                ForEach(coordinator.discoveredCanAdapters) { adapter in
                    Button {
                        coordinator.canManager.connect(adapterID: adapter.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(adapter.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text(adapter.supportsSTN ? "STN 硬件过滤 · 静默模式" : "ELM327 静默监听 · \(adapter.rssi) dBm")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.inkSecondary)
                            }
                            Spacer()
                            Text("监听")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.signalGreen)
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .voltCard(palette, radius: 16)
        }
    }

    // MARK: - Tab 2: Built-in Driving Simulator

    private var simulatorSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(
                get: { coordinator.isSimulatorActive },
                set: { coordinator.setSimulatorEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用本地驾驶模拟器")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("无实车连接时预览转向灯、车速、功率条与全屏 3D 地图")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .padding(16)
            .voltCard(palette, radius: 16)

            VStack(alignment: .leading, spacing: 10) {
                Text("选择模拟驾驶场景")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(DrivingScenario.allCases) { scenario in
                        let selected = coordinator.activeScenario == scenario && coordinator.isSimulatorActive
                        Button {
                            coordinator.selectScenario(scenario)
                        } label: {
                            Text(scenario.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? .white : palette.inkPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(selected ? palette.precisionBlue : palette.surfaceSubtle)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().padding(.vertical, 4)

                Text("模拟转向灯测试（仅本地界面演示）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)

                HStack(spacing: 10) {
                    Button("左转向") { coordinator.simulator.toggleManualLeftTurn() }
                        .buttonStyle(.bordered)
                    Button("双闪") { coordinator.simulator.toggleManualHazard() }
                        .buttonStyle(.bordered)
                    Button("右转向") { coordinator.simulator.toggleManualRightTurn() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(16)
            .voltCard(palette, radius: 16)
        }
    }
}
