import SwiftUI
import VoltDashCore

/// Adaptive Landscape (behind steering wheel) & Portrait (dash mount) Tesla-style Instrument Cluster.
/// Transitions seamlessly across Cluster / Split Map / Full-Screen Map with drift-proof gliding capsule rail.
public struct RootDashboardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject var coordinator: DashboardCoordinator
    @Namespace private var modePillNamespace

    private var palette: VoltPalette {
        VoltPalette(colorScheme: colorScheme, highContrast: contrast == .increased)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                palette.canvas.ignoresSafeArea()

                if coordinator.viewMode == .fullMap {
                    FullScreenMapView(coordinator: coordinator, palette: palette, isFullScreen: true)
                        .ignoresSafeArea()
                        .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        TurnSignalBar(
                            snapshot: coordinator.snapshot,
                            blinkerOn: coordinator.blinkerClockOn,
                            palette: palette,
                            onTapSecurity: { coordinator.showSecurityAuditSheet = true },
                            onTapConnect: { coordinator.showConnectionSheet = true }
                        )

                        if isLandscape {
                            landscapeContent(size: geo.size)
                        } else {
                            portraitContent
                        }

                        bottomModeDock
                            .padding(.horizontal, 16)
                            .padding(.bottom, isLandscape ? 8 : 12)
                            .padding(.top, 6)
                    }
                    .transition(.opacity)
                }

                // Subtle peripheral blind-spot edge glow strips (never obscuring digits)
                blindSpotEdgeOverlays
            }
            .animation(VoltMotion.moderate(reduceMotion: reduceMotion), value: coordinator.viewMode)
        }
        .sheet(isPresented: $coordinator.showConnectionSheet) {
            ConnectionPairingSheet(coordinator: coordinator, palette: palette)
        }
        .sheet(isPresented: $coordinator.showSecurityAuditSheet) {
            ReadOnlyAuditSheet(coordinator: coordinator, palette: palette)
        }
    }

    // MARK: - Landscape Cluster & Split Layouts (Behind Steering Wheel)

    @ViewBuilder
    private func landscapeContent(size: CGSize) -> some View {
        switch coordinator.viewMode {
        case .cluster:
            HStack(spacing: 14) {
                // Left Zone: Speed, PRND, Power/Regen Bar
                SpeedPowerCluster(
                    snapshot: coordinator.snapshot,
                    speedUnit: coordinator.speedUnit,
                    palette: palette,
                    compact: false
                )
                .padding(18)
                .frame(maxWidth: size.width * 0.34, maxHeight: .infinity)
                .voltCard(palette, radius: 22)

                // Center Stage: Minimalist 3D Road & Ego Vehicle Visualization
                RoadVisualizationView(
                    snapshot: coordinator.snapshot,
                    blinkerOn: coordinator.blinkerClockOn,
                    palette: palette
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(palette.surfacePrimary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )

                // Right Zone: Glanceable Battery, Synced Navigation & TPMS
                VStack(spacing: 12) {
                    BatteryRangeCard(
                        battery: coordinator.snapshot.battery,
                        speedUnit: coordinator.speedUnit,
                        palette: palette
                    )

                    SyncedNavigationCard(
                        nav: coordinator.snapshot.navigation,
                        speedUnit: coordinator.speedUnit,
                        palette: palette,
                        onOpenFullMap: {
                            withAnimation(VoltMotion.moderate(reduceMotion: reduceMotion)) {
                                coordinator.viewMode = .fullMap
                            }
                        }
                    )

                    ReadOnlyMediaCard(media: coordinator.snapshot.media, palette: palette)
                }
                .frame(width: min(300, size.width * 0.32))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)

        case .split:
            HStack(spacing: 14) {
                VStack(spacing: 12) {
                    SpeedPowerCluster(
                        snapshot: coordinator.snapshot,
                        speedUnit: coordinator.speedUnit,
                        palette: palette,
                        compact: true
                    )
                    .padding(16)
                    .voltCard(palette, radius: 20)

                    BatteryRangeCard(
                        battery: coordinator.snapshot.battery,
                        speedUnit: coordinator.speedUnit,
                        palette: palette
                    )
                }
                .frame(width: min(310, size.width * 0.37))

                FullScreenMapView(coordinator: coordinator, palette: palette, isFullScreen: false)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)

        case .fullMap:
            EmptyView()
        }
    }

    // MARK: - Portrait Cluster & Split Layouts

    @ViewBuilder
    private var portraitContent: some View {
        switch coordinator.viewMode {
        case .cluster:
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    SpeedPowerCluster(
                        snapshot: coordinator.snapshot,
                        speedUnit: coordinator.speedUnit,
                        palette: palette,
                        compact: false
                    )
                    .padding(20)
                    .voltCard(palette, radius: 22)

                    RoadVisualizationView(
                        snapshot: coordinator.snapshot,
                        blinkerOn: coordinator.blinkerClockOn,
                        palette: palette
                    )
                    .frame(height: 210)
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(palette.surfacePrimary)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )

                    BatteryRangeCard(
                        battery: coordinator.snapshot.battery,
                        speedUnit: coordinator.speedUnit,
                        palette: palette
                    )

                    SyncedNavigationCard(
                        nav: coordinator.snapshot.navigation,
                        speedUnit: coordinator.speedUnit,
                        palette: palette,
                        onOpenFullMap: {
                            withAnimation(VoltMotion.moderate(reduceMotion: reduceMotion)) {
                                coordinator.viewMode = .fullMap
                            }
                        }
                    )

                    TirePressureCard(
                        tires: coordinator.snapshot.tires,
                        unit: coordinator.pressureUnit,
                        palette: palette
                    )

                    ReadOnlyMediaCard(media: coordinator.snapshot.media, palette: palette)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }

        case .split:
            VStack(spacing: 12) {
                SpeedPowerCluster(
                    snapshot: coordinator.snapshot,
                    speedUnit: coordinator.speedUnit,
                    palette: palette,
                    compact: true
                )
                .padding(16)
                .voltCard(palette, radius: 20)

                FullScreenMapView(coordinator: coordinator, palette: palette, isFullScreen: false)
                    .frame(maxHeight: .infinity)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)

        case .fullMap:
            EmptyView()
        }
    }

    // MARK: - Layer 2 Floating Mode Dock (Drift-Proof Gliding Capsule Indicator)

    private var bottomModeDock: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(DashboardViewMode.allCases) { mode in
                    let isSelected = coordinator.viewMode == mode
                    Button {
                        withAnimation(VoltMotion.moderate(reduceMotion: reduceMotion)) {
                            coordinator.viewMode = mode
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.sfSymbol)
                                .font(.system(size: 13, weight: .semibold))
                            Text(mode.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.surfaceSubtle)
                                    .matchedGeometryEffect(id: "modeCapsule", in: modePillNamespace)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .voltFloatingChrome(palette, radius: 22)

            Spacer()

            // Quick Theme Toggle (Procrustes clean morphing icon)
            Button {
                withAnimation(VoltMotion.fast(reduceMotion: reduceMotion)) {
                    coordinator.themePreference = (colorScheme == .dark) ? .light : .dark
                }
            } label: {
                Image(systemName: colorScheme == .dark ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .frame(width: 40, height: 40)
                    .voltFloatingChrome(palette, radius: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换深浅色主题")

            // Quick Connection / Pairing Button
            Button {
                coordinator.showConnectionSheet = true
            } label: {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(coordinator.snapshot.bleConnected || coordinator.snapshot.canConnected ? palette.signalGreen : palette.inkPrimary)
                    .frame(width: 40, height: 40)
                    .voltFloatingChrome(palette, radius: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("车辆蓝牙与 CAN 连接")
        }
    }

    // MARK: - Subtle Blind-Spot Edge Strips

    private var blindSpotEdgeOverlays: some View {
        HStack {
            if coordinator.snapshot.assist.blindSpotLeft != .none {
                let c = coordinator.snapshot.assist.blindSpotLeft == .critical ? palette.safetyRed : palette.kineticAmber
                LinearGradient(colors: [c.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 18)
                    .ignoresSafeArea()
            }
            Spacer()
            if coordinator.snapshot.assist.blindSpotRight != .none {
                let c = coordinator.snapshot.assist.blindSpotRight == .critical ? palette.safetyRed : palette.kineticAmber
                LinearGradient(colors: [.clear, c.opacity(0.35)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 18)
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
    }
}
