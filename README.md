# VoltDash — Tesla 纯只读 iOS 仪表盘与全屏地图

一款灵感源自 Tesla 原厂极简仪表与 Dashla 的 **原生 iOS (SwiftUI + MapKit + CoreBluetooth) 驾驶仪表盘**，支持同步车速、功率/动能回收条、档位、转向灯、盲区、电量、续航、胎压、车机导航目的地，并支持一键切换 **全屏 3D 驾驶地图**。

> **核心安全底线：只能读取车辆信息，绝对无法更改任何中控或车身控制状态。**

---

## 四重物理与协议级「纯只读」安全保障

1. **车端密钥角色隔离（`Keys.Role.ROLE_VEHICLE_MONITOR = 5`）**
   - 通过车内实体 NFC 卡片配对 BLE 虚拟钥匙时，源码硬编码仅申请 `ROLE_VEHICLE_MONITOR`（只读监控角色）。Tesla 车机 VCSEC 与 CarServer 底层自身就会以 `INSUFFICIENT_PRIVILEGES` 拒绝该密钥发起的任何解锁、上锁、空调、充电、媒体或中控修改请求。
2. **编译期零控车代码**
   - 代码库中完全不存在任何写/控车 Protobuf 构造器（无 `RKEAction`、无 `ClosureMoveRequest`、无空调/充电/灯光/车窗/媒体控制结构）。媒体卡片仅展示歌名与歌手，不提供任何播放控制按钮。
3. **传输层运行时只读防火墙（`ReadOnlyFirewall`）**
   - 所有 BLE 与 OBD/CAN 蓝牙出站字节在加密与写入 CoreBluetooth 前均强制通过 `ReadOnlyFirewall` 白名单校验；仅放行 `SessionInfoRequest`、`VCSEC.InformationRequest`、`ROLE_VEHICLE_MONITOR` 配对以及 `CarServer.GetVehicleData`（tag 1），任何非只读标签立即抛出 `ReadOnlyViolationError` 并计入审计日志。
4. **CAN 总线硬件静默监听（`ATCSM0`）**
   - 接入蓝牙 CAN/OBD-II 模块时强制下发 `ATCSM0`（CAN Silent Monitoring），物理层面关闭收发器主动发送与 ACK，只听不发，绝不向车辆 CAN 总线注入任何帧。

---

## 双通道数据同步架构

| 通道 | 硬件要求 | 同步数据 | 刷新率 |
| --- | --- | --- | --- |
| **Tesla BLE 只读钥匙**（默认） | 零硬件（仅 iPhone） | 车速、档位、功率、电量 SoC、续航、充电功率、车机导航目的地/ETA/到达电量、4 轮胎压、车门/后备箱/哨兵状态、车内外温度、媒体展示、GPS（支持国内 GCJ-02 纠偏坐标） | ~3 Hz（内置 2026.44+ 固件 `0x12` Zlib 压缩响应解码，彻底规避 `RESPONSE_MTU_EXCEEDED`） |
| **CAN 静默监听模块**（可选） | OBDLink CX / MX+ / vLinker MC+ + Model 3/Y 转接线 | **左右转向灯、双闪（`0x3F5`）**、远近光/雾灯、**盲区预警与 Autopilot 状态（`0x399`）**、刹车/踏板/档位（`0x118`）、毫秒级车速（`0x257`）、高压功率（`0x132`）、UI 电量（`0x292`）、方向盘转角（`0x129`） | 60 Hz+ |
| **内置驾驶模拟器** | 无需实车 | 高速 AP 巡航、右变道 + 盲区预警、城市动能回收、超充驻车四套真实场景 | 20 Hz |

> **说明**：Tesla 官方 BLE `CarServer.GetVehicleData` 协议本身不下发转向灯与盲区信号（Dashla 独立模式亦然）。如仅使用零硬件 BLE 模式，仪表完整显示速度/电量/导航/胎压/地图；接入支持 `ATCSM0` 静默模式的蓝牙 CAN 模块后自动融合解锁毫秒级真实转向灯、远近光与盲区预警。

---

## 设计与交互亮点

- **Tesla 极简仪表语言 × Two-Layer Material Model**：深色夜行（`#000000` / `#141416` / `#1C1C1E`）与日间纯白（`#F5F5F7` / `#FFFFFF`）双模式；内容卡片采用纯实色沉静材质，仅悬浮模式栏与全屏地图 HUD 胶囊采用毛玻璃并支持 `Reduce Transparency` 实色降级。
- **三视图无感切换**：**仪表集群** / **分屏导航** / **全屏 3D Apple MapKit**（自动同步车机导航目的地绘制路线，顶部悬浮精简车速、同步转向灯闪烁条、电量与 ETA）。
- **严谨动效与无障碍**：全数值等宽防抖（`.monospacedDigit()` / `tabular-nums`）、零过冲三阶缓动曲线、横竖屏自适应、完整适配 `Reduce Motion` / `Reduce Transparency` / `Increased Contrast`。

---

## 直接下载 `.ipa` 侧载安装到 iPhone（支持 iOS 16.0+ / iPhone X）

前往 [GitHub Releases 最新版本](https://github.com/yi-2-yi/tesla-dash-ios/releases/latest) 直接下载自动编译好的真机 ARM64 未签名安装包 `VoltDash-v1.1.3-ios16-unsigned.ipa`（兼容 **iOS 16.0+ 及 iPhone X OLED 屏**）：

### 方式 A：TrollStore 2（iOS 16.0–16.6.1 巨魔强烈推荐，永久免签）
- 如果你的 iPhone X 处于 iOS 16.0–16.6.1，安装 TrollStore 2 后直接导入 `.ipa` 即可**永久免签运行、无需 7 天续签**，非常适合长期固定在方向盘后做专用 OLED 仪表。

### 方式 B：SideStore / AltStore（免插线续签）
1. 在 iPhone Safari 中打开 [Releases 页面](https://github.com/yi-2-yi/tesla-dash-ios/releases/latest) 下载 `VoltDash-v1.1.3-ios16-unsigned.ipa`。
2. 在「文件」App 中点击该 `.ipa`，选择 **共享 → 用 SideStore / AltStore 打开**，等待签名安装完成。

### 方式 C：Sideloadly（Windows / Mac 一键安装）
1. 在电脑下载并打开 [Sideloadly](https://sideloadly.io/)，用数据线连接 iPhone。
2. 将 `VoltDash-v1.1.3-ios16-unsigned.ipa` 拖入窗口，填入你的 Apple ID，点击 **Start** 安装。

### 首次打开前（仅 SideStore / AltStore / Sideloadly 签名版需要）
1. **信任开发者证书**：前往 iPhone **设置 → 通用 → VPN 与设备管理**，点击你的 Apple ID 证书并选择「信任」。
2. **开启开发者模式**：前往 **设置 → 隐私与安全性 → 开发者模式** 开启并按提示重启（仅首次侧载需要；TrollStore 无需此步）。
3. 打开 **VoltDash**，授予蓝牙与定位权限后即可在内置模拟器中直接体验，或在「连接车辆」页输入 VIN 配对只读钥匙。

---

## 本地编译（开发者 / Xcode）

### 1. 运行核心协议、CAN DBC 与只读防火墙单元测试
```bash
swift test
```

### 2. 生成并打开原生 iOS Xcode 工程
```bash
brew install xcodegen
xcodegen generate
open VoltDash.xcodeproj
```
在 Xcode 中选择您的签名团队（Signing & Capabilities），连接 iPhone 真机即可直接安装运行（支持 iOS 16.0+，横屏方向盘后放置或竖屏支架均可）。

### 3. 浏览器高保真原型预览
直接用浏览器打开 [Preview/index.html](Preview/index.html) 即可交互体验横竖屏仪表、转向灯脉冲、全屏 3D 地图与实时只读防火墙写拦截测试。

---

## 目录结构

```text
├── Package.swift                             # VoltDashCore SwiftPM 包（零第三方依赖）
├── project.yml                               # XcodeGen 原生 iOS 工程配置
├── Sources/VoltDashCore/
│   ├── Models/TelemetrySnapshot.swift        # 统一只读遥测数据模型
│   ├── Security/ReadOnlyFirewall.swift       # BLE + CAN 传输层只读白名单防火墙与审计日志
│   ├── Protocol/                             # 零依赖 Proto3 编解码、2字节分帧、2026+ Zlib 解压
│   ├── Crypto/                               # CryptoKit P-256 ECDH、TLV AAD、AES-128-GCM 会话
│   ├── CAN/                                  # Model 3/Y DBC 解码器（0x3F5 等）与 ATCSM0 解析器
│   └── Engine/TelemetryFusionEngine.swift    # CAN + BLE + CoreLocation 多源优先级融合引擎
├── VoltDashApp/
│   ├── App/                                  # SwiftUI 入口（行车常亮防息屏）与状态协调器
│   ├── Hardware/                             # Keychain、CoreBluetooth BLE/CAN、CoreLocation、模拟器
│   └── UI/                                   # Tesla 极简设计系统、仪表组件、全屏 MapKit、配对与审计页
├── Tests/VoltDashCoreTests/                  # 只读防火墙拦截证明、加密/Zlib 与 CAN DBC 单测
└── Preview/index.html                        # 高保真交互网页原型
```
