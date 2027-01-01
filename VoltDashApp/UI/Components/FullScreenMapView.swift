import SwiftUI
import MapKit
import VoltDashCore

/// Edge-to-edge native Apple MapKit view with 3D heading-up driving camera,
/// Tesla synced destination polyline, and floating frosted-glass HUD capsules
/// (speed, gear, turn signals, battery, arrival ETA) that never obstruct the route ahead.
public struct FullScreenMapView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var coordinator: DashboardCoordinator
    let palette: VoltPalette
    let isFullScreen: Bool

    @State private var cameraPosition: MapCameraPosition = .automatic

    private var vehicleCoord: CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: coordinator.snapshot.location.latitude,
            longitude: coordinator.snapshot.location.longitude
        )
    }

    private var destCoord: CLLocationCoordinate2D? {
        guard coordinator.snapshot.navigation.isActive,
              let lat = coordinator.snapshot.navigation.destinationLatitude,
              let lon = coordinator.snapshot.navigation.destinationLongitude else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    public var body: some View {
        ZStack {
            Map(position: $cameraPosition) {
                // Vehicle heading-aligned directional puck
                Annotation("", coordinate: vehicleCoord, anchor: .center) {
                    ZStack {
                        Circle()
                            .fill(palette.precisionBlue.opacity(0.22))
                            .frame(width: 38, height: 38)
                        Circle()
                            .fill(palette.precisionBlue)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                    }
                }

                // Synced Tesla navigation destination marker
                if let dest = destCoord {
                    Annotation(coordinator.snapshot.navigation.destinationName, coordinate: dest) {
                        ZStack {
                            Circle()
                                .fill(palette.kineticAmber)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        }
                    }
                }

                // Synced Apple MapKit driving route polyline
                if let route = coordinator.activeMapRoute {
                    MapPolyline(route.polyline)
                        .stroke(palette.precisionBlue, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
            }
            .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: true))
            .mapControls {
                MapCompass()
                    .mapControlVisibility(.hidden)
            }
            .onAppear { updateCamera(animated: false) }
            .onChange(of: coordinator.snapshot.location.latitude) { _, _ in
                if coordinator.isMapFollowingVehicle {
                    updateCamera(animated: !reduceMotion)
                }
            }
            .onChange(of: coordinator.isMapFollowingVehicle) { _, _ in
                updateCamera(animated: !reduceMotion)
            }

            // Full-Screen Floating HUD Overlay (Layer 2 Frosted Chrome ONLY)
            if isFullScreen {
                VStack {
                    fullScreenTopHUD
                    Spacer()
                    fullScreenBottomBar
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                // Compact corner follow/expand buttons in Split mode
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 8) {
                            mapFollowButton
                            Button {
                                withAnimation(VoltMotion.moderate(reduceMotion: reduceMotion)) {
                                    coordinator.viewMode = .fullMap
                                }
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 36, height: 36)
                                    .voltFloatingChrome(palette, radius: 12)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("全屏显示地图")
                        }
                    }
                    Spacer()
                }
                .padding(12)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isFullScreen ? 0 : 20, style: .continuous))
    }

    private var fullScreenTopHUD: some View {
        let s = coordinator.snapshot
        let speedInt = Int(round(coordinator.speedUnit.convert(fromKph: s.speedKph)))
        let leftLit = s.turnSignals.leftActive && (reduceMotion || coordinator.blinkerClockOn)
        let rightLit = s.turnSignals.rightActive && (reduceMotion || coordinator.blinkerClockOn)

        return HStack(spacing: 10) {
            // Compact Speed + Gear Capsule
            HStack(spacing: 10) {
                Text("\(speedInt)")
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .tracking(-1.2)
                    .monospacedDigit()
                    .foregroundStyle(palette.inkPrimary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(s.gear.rawValue)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.precisionBlue)
                    Text(coordinator.speedUnit.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }

                if let lim = s.assist.speedLimitKph {
                    Text("\(Int(round(coordinator.speedUnit.convert(fromKph: Double(lim)))))")
                        .font(.system(size: 13, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.inkSecondary.opacity(0.65), lineWidth: 1.5)
                        )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .voltFloatingChrome(palette, radius: 18)

            Spacer(minLength: 4)

            // Synchronized Turn Signal HUD Pill (visible even on Full-Screen Map!)
            HStack(spacing: 14) {
                TurnChevronShape(pointsLeft: true)
                    .fill(leftLit ? palette.signalGreen : palette.inkMuted.opacity(0.4))
                    .frame(width: 22, height: 17)

                if s.assist.autopilotState.isEngaged {
                    Image(systemName: "steeringwheel")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.precisionBlue)
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.signalGreen)
                }

                TurnChevronShape(pointsLeft: false)
                    .fill(rightLit ? palette.signalGreen : palette.inkMuted.opacity(0.4))
                    .frame(width: 22, height: 17)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .voltFloatingChrome(palette, radius: 18)

            Spacer(minLength: 4)

            // Battery % + Exit Full-Screen Button
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: s.battery.isCharging ? "bolt.fill" : "battery.75percent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(s.battery.socPercent <= 20 ? palette.kineticAmber : palette.signalGreen)
                    Text("\(Int(round(s.battery.socPercent)))%")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkPrimary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .voltFloatingChrome(palette, radius: 18)

                Button {
                    withAnimation(VoltMotion.moderate(reduceMotion: reduceMotion)) {
                        coordinator.viewMode = .cluster
                    }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .frame(width: 40, height: 40)
                        .voltFloatingChrome(palette, radius: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回仪表视图")
            }
        }
    }

    private var fullScreenBottomBar: some View {
        let nav = coordinator.snapshot.navigation
        return HStack(spacing: 10) {
            if nav.isActive {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nav.destinationName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        HStack(spacing: 10) {
                            Text("\(Int(round(nav.minutesToArrival))) 分钟")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.precisionBlue)
                            Text(String(format: "%.1f %@", coordinator.speedUnit.convertDistance(fromKm: nav.kmToArrival), coordinator.speedUnit.distanceLabel))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(palette.inkSecondary)
                            if let arrival = nav.arrivalEnergyPercent {
                                Text("到达 \(Int(round(arrival)))%")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(arrival < 15 ? palette.kineticAmber : palette.signalGreen)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .voltFloatingChrome(palette, radius: 18)
            }

            Spacer()

            mapFollowButton
        }
    }

    private var mapFollowButton: some View {
        Button {
            withAnimation(VoltMotion.fast(reduceMotion: reduceMotion)) {
                coordinator.isMapFollowingVehicle.toggle()
            }
        } label: {
            Image(systemName: coordinator.isMapFollowingVehicle ? "location.north.fill" : "map")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(coordinator.isMapFollowingVehicle ? palette.precisionBlue : palette.inkPrimary)
                .frame(width: 40, height: 40)
                .voltFloatingChrome(palette, radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(coordinator.isMapFollowingVehicle ? "3D 车头跟随中" : "切换车头跟随")
    }

    private func updateCamera(animated: Bool) {
        let target: MapCameraPosition
        if coordinator.isMapFollowingVehicle {
            target = .camera(
                MapCamera(
                    centerCoordinate: vehicleCoord,
                    distance: isFullScreen ? 520 : 680,
                    heading: coordinator.snapshot.location.headingDeg,
                    pitch: 52
                )
            )
        } else if let route = coordinator.activeMapRoute {
            target = .rect(route.polyline.boundingMapRect)
        } else {
            target = .camera(MapCamera(centerCoordinate: vehicleCoord, distance: 3500, heading: 0, pitch: 0))
        }

        if animated {
            withAnimation(VoltMotion.slow(reduceMotion: reduceMotion)) {
                cameraPosition = target
            }
        } else {
            cameraPosition = target
        }
    }
}
