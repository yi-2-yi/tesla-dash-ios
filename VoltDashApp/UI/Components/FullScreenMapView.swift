import SwiftUI
import MapKit
import UIKit
import VoltDashCore

/// iOS 16.0+ Native 3D `MKMapView` bridge (supports iPhone X OLED on iOS 16 through latest iOS).
///
/// Fixed real-world driving behaviors:
/// - Does NOT fight with 360ms blinker redraws: updates camera only when position/heading/mode actually changed.
/// - Allows free user pinch-zoom & pan in Overview mode (fits route bounds once per switch/route update).
/// - Renders crisp Precision Blue driving polyline, dashed fallback line while routing/offline,
///   directional vehicle arrow puck, and synced destination pin.
private struct VoltDrivingMapRepresentable: UIViewRepresentable {
    let vehicleCoordinate: CLLocationCoordinate2D
    let hasValidLocation: Bool
    let headingDeg: Double
    let destinationCoordinate: CLLocationCoordinate2D?
    let destinationTitle: String
    let route: MKRoute?
    let isFollowing: Bool
    let isFullScreen: Bool
    let isDark: Bool
    let reduceMotion: Bool
    let onUserInteracted: () -> Void

    final class Coordinator: NSObject, MKMapViewDelegate {
        let vehicleAnnotation = MKPointAnnotation()
        let destinationAnnotation = MKPointAnnotation()
        var currentRouteOverlay: MKPolyline?
        var fallbackGuideOverlay: MKPolyline?
        var isDark: Bool = true
        var hasSetInitialCamera = false
        var lastFollowCoord: CLLocationCoordinate2D?
        var lastFollowHeading: Double = -999
        var lastIsFollowing: Bool = true
        var lastIsFullScreen: Bool = false
        var hasFittedCurrentOverview = false
        var userPannedOutOfFollow = false
        var isProgrammaticCameraMove = false
        var lastFallbackOrigin: CLLocationCoordinate2D?
        var lastFallbackDest: CLLocationCoordinate2D?
        var onUserInteracted: (() -> Void)?

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            // Detect direct finger pan/pinch gesture so auto-follow yields gracefully to the user
            if !isProgrammaticCameraMove,
               let gestureRecognizers = mapView.subviews.first?.gestureRecognizers,
               gestureRecognizers.contains(where: { $0.state == .began || $0.state == .changed }) {
                userPannedOutOfFollow = true
                hasFittedCurrentOverview = true
                let cb = onUserInteracted
                DispatchQueue.main.async {
                    cb?()
                }
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                let blue = isDark
                    ? UIColor(red: 59 / 255, green: 158 / 255, blue: 255 / 255, alpha: 1)
                    : UIColor(red: 29 / 255, green: 99 / 255, blue: 198 / 255, alpha: 1)
                if polyline === fallbackGuideOverlay {
                    renderer.strokeColor = blue.withAlphaComponent(0.65)
                    renderer.lineWidth = 4.0
                    renderer.lineDashPattern = [8, 8]
                } else {
                    renderer.strokeColor = blue
                    renderer.lineWidth = 7.0
                }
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
                view.image = Self.makeDirectionalPuck(
                    fill: isDark
                        ? UIColor(red: 59 / 255, green: 158 / 255, blue: 255 / 255, alpha: 1)
                        : UIColor(red: 29 / 255, green: 99 / 255, blue: 198 / 255, alpha: 1)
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

        private static func makeDirectionalPuck(fill: UIColor) -> UIImage {
            let size = CGSize(width: 44, height: 44)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                fill.withAlphaComponent(0.22).setFill()
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 40, height: 40))

                // Crisp navigation chevron pointing up (north / heading-aligned)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 22, y: 9))
                path.addLine(to: CGPoint(x: 32, y: 31))
                path.addLine(to: CGPoint(x: 22, y: 26))
                path.addLine(to: CGPoint(x: 12, y: 31))
                path.close()

                fill.setFill()
                path.fill()
                UIColor.white.setStroke()
                path.lineWidth = 2.4
                path.lineJoinStyle = .round
                path.stroke()
            }
        }

        private static func makeDestinationDot(fill: UIColor) -> UIImage {
            let size = CGSize(width: 24, height: 24)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                UIColor.white.setFill()
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
                fill.setFill()
                cg.fillEllipse(in: CGRect(x: 5, y: 5, width: 14, height: 14))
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

        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        config.showsTraffic = true
        mapView.preferredConfiguration = config
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let coord = context.coordinator
        coord.onUserInteracted = onUserInteracted
        let themeChanged = coord.isDark != isDark
        coord.isDark = isDark
        mapView.overrideUserInterfaceStyle = isDark ? .dark : .light

        // When waiting for first live GPS fix (e.g. just switched from Simulator to Real Car),
        // wipe any stale simulator pins/polylines cleanly instead of leaving Cupertino on screen.
        guard hasValidLocation else {
            if let old = coord.currentRouteOverlay {
                mapView.removeOverlay(old)
                coord.currentRouteOverlay = nil
            }
            if let fb = coord.fallbackGuideOverlay {
                mapView.removeOverlay(fb)
                coord.fallbackGuideOverlay = nil
                coord.lastFallbackOrigin = nil
                coord.lastFallbackDest = nil
            }
            if mapView.annotations.contains(where: { $0 === coord.vehicleAnnotation }) {
                mapView.removeAnnotation(coord.vehicleAnnotation)
            }
            if mapView.annotations.contains(where: { $0 === coord.destinationAnnotation }) {
                mapView.removeAnnotation(coord.destinationAnnotation)
            }
            coord.hasSetInitialCamera = false
            coord.lastFollowCoord = nil
            coord.hasFittedCurrentOverview = false
            return
        }

        // 1. Vehicle annotation
        coord.vehicleAnnotation.coordinate = vehicleCoordinate
        if !mapView.annotations.contains(where: { $0 === coord.vehicleAnnotation }) {
            mapView.addAnnotation(coord.vehicleAnnotation)
        }
        // Rotate puck relative to camera heading so arrow always points along true heading
        if let puckView = mapView.view(for: coord.vehicleAnnotation) {
            let relativeDeg = isFollowing ? 0 : (headingDeg - mapView.camera.heading)
            puckView.transform = CGAffineTransform(rotationAngle: CGFloat(relativeDeg * .pi / 180.0))
        }

        // 2. Destination annotation
        if let dest = destinationCoordinate {
            coord.destinationAnnotation.coordinate = dest
            coord.destinationAnnotation.title = destinationTitle
            if !mapView.annotations.contains(where: { $0 === coord.destinationAnnotation }) {
                mapView.addAnnotation(coord.destinationAnnotation)
            }
        } else if mapView.annotations.contains(where: { $0 === coord.destinationAnnotation }) {
            mapView.removeAnnotation(coord.destinationAnnotation)
        }

        // 3. Route polyline overlay (or non-flickering dashed direct guide while offline / calculating)
        let newPolyline = route?.polyline
        if coord.currentRouteOverlay !== newPolyline || themeChanged {
            if let old = coord.currentRouteOverlay {
                mapView.removeOverlay(old)
            }
            if let poly = newPolyline {
                if let fb = coord.fallbackGuideOverlay {
                    mapView.removeOverlay(fb)
                    coord.fallbackGuideOverlay = nil
                    coord.lastFallbackOrigin = nil
                    coord.lastFallbackDest = nil
                }
                mapView.addOverlay(poly, level: .aboveRoads)
                if !coord.userPannedOutOfFollow {
                    coord.hasFittedCurrentOverview = false
                }
            }
            coord.currentRouteOverlay = newPolyline
        }

        if newPolyline == nil, let dest = destinationCoordinate {
            let originMoved: Bool = {
                guard let prev = coord.lastFallbackOrigin else { return true }
                return CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                    .distance(from: CLLocation(latitude: vehicleCoordinate.latitude, longitude: vehicleCoordinate.longitude)) > 15
            }()
            let destMoved: Bool = {
                guard let prev = coord.lastFallbackDest else { return true }
                return CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                    .distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude)) > 15
            }()
            if coord.fallbackGuideOverlay == nil || originMoved || destMoved || themeChanged {
                if let oldFb = coord.fallbackGuideOverlay {
                    mapView.removeOverlay(oldFb)
                }
                var pts = [vehicleCoordinate, dest]
                let fb = MKPolyline(coordinates: &pts, count: 2)
                coord.fallbackGuideOverlay = fb
                coord.lastFallbackOrigin = vehicleCoordinate
                coord.lastFallbackDest = dest
                mapView.addOverlay(fb, level: .aboveRoads)
            }
        } else if newPolyline == nil, let oldFb = coord.fallbackGuideOverlay {
            mapView.removeOverlay(oldFb)
            coord.fallbackGuideOverlay = nil
            coord.lastFallbackOrigin = nil
            coord.lastFallbackDest = nil
        }

        // 4. Smart non-fighting Camera Updates
        let modeChanged = (coord.lastIsFollowing != isFollowing) || (coord.lastIsFullScreen != isFullScreen)
        coord.lastIsFollowing = isFollowing
        coord.lastIsFullScreen = isFullScreen

        if isFollowing {
            coord.hasFittedCurrentOverview = false
            coord.userPannedOutOfFollow = false
            let movedMeters: Double = {
                guard let prev = coord.lastFollowCoord else { return 9999 }
                return CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                    .distance(from: CLLocation(latitude: vehicleCoordinate.latitude, longitude: vehicleCoordinate.longitude))
            }()
            let headingDelta = abs(headingDeg - coord.lastFollowHeading)
            let wrappedHeadingDelta = min(headingDelta, 360 - headingDelta)

            if !coord.hasSetInitialCamera || modeChanged || movedMeters >= 2.0 || wrappedHeadingDelta >= 2.5 {
                let animated = coord.hasSetInitialCamera && !reduceMotion
                coord.hasSetInitialCamera = true
                coord.lastFollowCoord = vehicleCoordinate
                coord.lastFollowHeading = headingDeg

                let camera = MKMapCamera(
                    lookingAtCenter: vehicleCoordinate,
                    fromDistance: isFullScreen ? 460 : 620,
                    pitch: 50,
                    heading: headingDeg
                )
                coord.isProgrammaticCameraMove = true
                mapView.setCamera(camera, animated: animated)
                coord.isProgrammaticCameraMove = false
            }
        } else if !coord.userPannedOutOfFollow && (modeChanged || !coord.hasFittedCurrentOverview) {
            coord.hasFittedCurrentOverview = true
            let animated = coord.hasSetInitialCamera && !reduceMotion
            coord.hasSetInitialCamera = true
            coord.isProgrammaticCameraMove = true

            if let poly = newPolyline {
                let padding = UIEdgeInsets(top: 110, left: 36, bottom: 96, right: 36)
                mapView.setVisibleMapRect(poly.boundingMapRect, edgePadding: padding, animated: animated)
            } else if let dest = destinationCoordinate {
                let p1 = MKMapPoint(vehicleCoordinate)
                let p2 = MKMapPoint(dest)
                let rect = MKMapRect(
                    x: min(p1.x, p2.x),
                    y: min(p1.y, p2.y),
                    width: max(abs(p1.x - p2.x), 800),
                    height: max(abs(p1.y - p2.y), 800)
                )
                let padding = UIEdgeInsets(top: 110, left: 36, bottom: 96, right: 36)
                mapView.setVisibleMapRect(rect, edgePadding: padding, animated: animated)
            } else {
                let camera = MKMapCamera(lookingAtCenter: vehicleCoordinate, fromDistance: 2800, pitch: 0, heading: 0)
                mapView.setCamera(camera, animated: animated)
            }
            coord.isProgrammaticCameraMove = false
        }
    }
}

/// Edge-to-edge native Apple MapKit view (iOS 16.0+ compatible) with 3D heading-up driving camera,
/// Tesla synced destination polyline, next-turn maneuver pill, and floating frosted-glass HUD capsules.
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
        guard coordinator.snapshot.navigation.isActive else { return nil }
        if let lat = coordinator.snapshot.navigation.destinationLatitude,
           let lon = coordinator.snapshot.navigation.destinationLongitude,
           abs(lat) > 0.001 || abs(lon) > 0.001 {
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        return coordinator.resolvedDestinationCoordinate
    }

    public var body: some View {
        ZStack {
            VoltDrivingMapRepresentable(
                vehicleCoordinate: vehicleCoord,
                hasValidLocation: coordinator.snapshot.location.isValid,
                headingDeg: coordinator.snapshot.location.headingDeg,
                destinationCoordinate: destCoord,
                destinationTitle: coordinator.snapshot.navigation.destinationName,
                route: coordinator.activeMapRoute,
                isFollowing: coordinator.isMapFollowingVehicle,
                isFullScreen: isFullScreen,
                isDark: palette.colorScheme == .dark,
                reduceMotion: reduceMotion,
                onUserInteracted: {
                    if coordinator.isMapFollowingVehicle {
                        coordinator.isMapFollowingVehicle = false
                    }
                }
            )

            // Waiting for first real GPS fix indicator (never shows fake Cupertino coordinates)
            if !coordinator.snapshot.location.isValid {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("正在同步车辆 / iPhone 实时定位…")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .voltFloatingChrome(palette, radius: 18)
            }

            // Full-Screen Floating HUD Overlay (Layer 2 Frosted Chrome ONLY)
            if isFullScreen {
                VStack(spacing: 8) {
                    fullScreenTopHUD
                    if let cue = coordinator.nextTurnCue, coordinator.snapshot.navigation.isActive {
                        nextTurnBanner(cue)
                    }
                    Spacer()
                    fullScreenBottomBar
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                // Compact corner follow/reroute/expand buttons in Split mode
                VStack {
                    HStack {
                        if let cue = coordinator.nextTurnCue, coordinator.snapshot.navigation.isActive {
                            nextTurnBanner(cue)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            if coordinator.snapshot.navigation.isActive {
                                rerouteButton
                            }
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

    private func nextTurnBanner(_ cue: NextTurnCue) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.turn.up.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.precisionBlue)
            Text(formatStepDistance(cue.distanceMeters))
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(palette.inkPrimary)
            Text(cue.instruction)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .voltFloatingChrome(palette, radius: 16)
    }

    private func formatStepDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        let rounded = max(10, Int((meters / 10.0).rounded()) * 10)
        return "\(rounded) m"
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

            // Synchronized Turn Signal HUD Pill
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.destinationName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        if nav.minutesToArrival > 0 {
                            Text("\(Int(round(nav.minutesToArrival))) 分钟")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.precisionBlue)
                        }
                        if nav.kmToArrival > 0 {
                            Text(String(format: "%.1f %@", coordinator.speedUnit.convertDistance(fromKm: nav.kmToArrival), coordinator.speedUnit.distanceLabel))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(palette.inkSecondary)
                        }
                        if let arrival = nav.arrivalEnergyPercent {
                            Text("到达 \(Int(round(arrival)))%")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(arrival < 15 ? palette.kineticAmber : palette.signalGreen)
                        }
                        if let msg = coordinator.routeStatusMessage {
                            Text(msg)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.kineticAmber)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .voltFloatingChrome(palette, radius: 18)
            }

            Spacer()

            if nav.isActive {
                rerouteButton
            }
            mapFollowButton
        }
    }

    private var rerouteButton: some View {
        Button {
            coordinator.syncRouteIfNeeded(force: true)
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .frame(width: 40, height: 40)
                .voltFloatingChrome(palette, radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("重新规划路线")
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
