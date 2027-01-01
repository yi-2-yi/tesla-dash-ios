import SwiftUI
import MapKit
import UIKit
import VoltDashCore

/// iOS 16.0+ Native 3D `MKMapView` bridge (supports iPhone X OLED on iOS 16 through latest iOS).
/// Renders realistic 3D driving elevation, muted automotive emphasis, traffic overlay,
/// Precision Blue synced route polyline, and smooth heading-up camera tracking.
private struct VoltDrivingMapRepresentable: UIViewRepresentable {
    let vehicleCoordinate: CLLocationCoordinate2D
    let headingDeg: Double
    let destinationCoordinate: CLLocationCoordinate2D?
    let destinationTitle: String
    let route: MKRoute?
    let isFollowing: Bool
    let isFullScreen: Bool
    let isDark: Bool
    let reduceMotion: Bool

    final class Coordinator: NSObject, MKMapViewDelegate {
        let vehicleAnnotation = MKPointAnnotation()
        let destinationAnnotation = MKPointAnnotation()
        var currentOverlay: MKPolyline?
        var isDark: Bool = true
        var hasSetInitialCamera = false

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.strokeColor = isDark
                    ? UIColor(red: 59 / 255, green: 158 / 255, blue: 255 / 255, alpha: 1)
                    : UIColor(red: 29 / 255, green: 99 / 255, blue: 198 / 255, alpha: 1)
                renderer.lineWidth = 6.5
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation === vehicleAnnotation {
                let id = "VoltVehiclePuck"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.canShowCallout = false
                view.image = Self.makePuckImage(
                    fill: isDark
                        ? UIColor(red: 59 / 255, green: 158 / 255, blue: 255 / 255, alpha: 1)
                        : UIColor(red: 29 / 255, green: 99 / 255, blue: 198 / 255, alpha: 1),
                    haloAlpha: 0.24
                )
                view.centerOffset = .zero
                return view
            }

            if annotation === destinationAnnotation {
                let id = "VoltDestinationPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.canShowCallout = true
                view.image = Self.makeDestinationDot(
                    fill: isDark
                        ? UIColor(red: 255 / 255, green: 120 / 255, blue: 51 / 255, alpha: 1)
                        : UIColor(red: 217 / 255, green: 78 / 255, blue: 15 / 255, alpha: 1)
                )
                return view
            }

            return nil
        }

        private static func makePuckImage(fill: UIColor, haloAlpha: CGFloat) -> UIImage {
            let size = CGSize(width: 40, height: 40)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                fill.withAlphaComponent(haloAlpha).setFill()
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 36, height: 36))

                UIColor.white.setFill()
                cg.fillEllipse(in: CGRect(x: 10, y: 10, width: 20, height: 20))

                fill.setFill()
                cg.fillEllipse(in: CGRect(x: 12.5, y: 12.5, width: 15, height: 15))
            }
        }

        private static func makeDestinationDot(fill: UIColor) -> UIImage {
            let size = CGSize(width: 22, height: 22)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                UIColor.white.setFill()
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 18, height: 18))
                fill.setFill()
                cg.fillEllipse(in: CGRect(x: 4.5, y: 4.5, width: 13, height: 13))
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsCompass = false
        mapView.showsScale = false
        mapView.showsUserLocation = false
        mapView.isPitchEnabled = true
        mapView.isRotateEnabled = true

        // iOS 16.0 native MKStandardMapConfiguration (clean automotive muted style + traffic)
        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        config.showsTraffic = true
        mapView.preferredConfiguration = config

        context.coordinator.vehicleAnnotation.coordinate = vehicleCoordinate
        mapView.addAnnotation(context.coordinator.vehicleAnnotation)
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coord = context.coordinator
        coord.isDark = isDark
        mapView.overrideUserInterfaceStyle = isDark ? .dark : .light

        // Update ego vehicle coordinate smoothly
        coord.vehicleAnnotation.coordinate = vehicleCoordinate

        // Sync destination annotation
        if let dest = destinationCoordinate {
            coord.destinationAnnotation.coordinate = dest
            coord.destinationAnnotation.title = destinationTitle
            if !mapView.annotations.contains(where: { $0 === coord.destinationAnnotation }) {
                mapView.addAnnotation(coord.destinationAnnotation)
            }
        } else if mapView.annotations.contains(where: { $0 === coord.destinationAnnotation }) {
            mapView.removeAnnotation(coord.destinationAnnotation)
        }

        // Sync route polyline overlay
        let newPolyline = route?.polyline
        if coord.currentOverlay !== newPolyline {
            if let old = coord.currentOverlay {
                mapView.removeOverlay(old)
            }
            if let poly = newPolyline {
                mapView.addOverlay(poly, level: .aboveRoads)
            }
            coord.currentOverlay = newPolyline
        }

        // Update 3D driving camera
        let animated = coord.hasSetInitialCamera && !reduceMotion
        coord.hasSetInitialCamera = true

        if isFollowing {
            let camera = MKMapCamera(
                lookingAtCenter: vehicleCoordinate,
                fromDistance: isFullScreen ? 520 : 680,
                pitch: 52,
                heading: headingDeg
            )
            mapView.setCamera(camera, animated: animated)
        } else if let poly = newPolyline {
            let padding = UIEdgeInsets(top: 84, left: 32, bottom: 84, right: 32)
            mapView.setVisibleMapRect(poly.boundingMapRect, edgePadding: padding, animated: animated)
        } else {
            let camera = MKMapCamera(
                lookingAtCenter: vehicleCoordinate,
                fromDistance: 3200,
                pitch: 0,
                heading: 0
            )
            mapView.setCamera(camera, animated: animated)
        }
    }
}

/// Edge-to-edge native Apple MapKit view (iOS 16.0+ compatible) with 3D heading-up driving camera,
/// Tesla synced destination polyline, and floating frosted-glass HUD capsules
/// (speed, gear, turn signals, battery, arrival ETA) that never obstruct the route ahead.
public struct FullScreenMapView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: DashboardCoordinator
    let palette: VoltPalette
    let isFullScreen: Bool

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
            VoltDrivingMapRepresentable(
                vehicleCoordinate: vehicleCoord,
                headingDeg: coordinator.snapshot.location.headingDeg,
                destinationCoordinate: destCoord,
                destinationTitle: coordinator.snapshot.navigation.destinationName,
                route: coordinator.activeMapRoute,
                isFollowing: coordinator.isMapFollowingVehicle,
                isFullScreen: isFullScreen,
                isDark: palette.colorScheme == .dark,
                reduceMotion: reduceMotion
            )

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
                    Image(systemName: s.battery.isCharging ? "bolt.fill" : "battery.75")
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
}
