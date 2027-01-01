import Foundation
import CoreLocation
import MapKit

public struct NextTurnCue: Equatable, Sendable {
    public let instruction: String
    public let distanceMeters: Double
}

/// Smooth iOS CoreLocation provider + smart Apple MapKit route planner for Tesla synced destinations.
///
/// Key protections against real-world iOS MapKit pitfalls:
/// - Respects Apple `MKDirections` rate limits (calculates once per destination, recalculates only on >140m off-route with 15s cooldown).
/// - Automatically retries after 8s if a route calculation fails (e.g. garage / brief tunnel) instead of caching failure forever.
/// - Falls back to `MKLocalSearch` geocoding near the vehicle if Tesla sends `active_route_destination` without coordinates.
/// - Strictly read-only — never sends destinations back to the Tesla center console.
@MainActor
public final class LocationHeadingProvider: NSObject {
    private let manager = CLLocationManager()
    private var currentRoute: MKRoute?
    private var activeDestinationCoord: CLLocationCoordinate2D?
    private var activeDestinationName: String = ""
    private var lastCalculatedAt: Date = .distantPast
    private var lastFailedAt: Date = .distantPast
    private var isCalculatingRoute = false
    private var geocodedCache: [String: CLLocationCoordinate2D] = [:]
    private var activeDirections: MKDirections?
    private var routeGeneration: UInt64 = 0

    public var onLocationUpdate: ((Double, Double, Double) -> Void)?
    public var onRouteUpdated: ((MKRoute?, CLLocationCoordinate2D?, NextTurnCue?, String?) -> Void)?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
    }

    public func requestAndStart() {
        let status = manager.authorizationStatus
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
            manager.startUpdatingHeading()
        }
    }

    public func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Synchronizes an Apple MapKit driving route from `origin` to Tesla's synced destination.
    /// Avoids redundant API requests while moving along the route, and auto-recalculates if off-route.
    public func syncRoute(
        from origin: CLLocationCoordinate2D,
        destinationCoordinate: CLLocationCoordinate2D?,
        destinationName: String,
        force: Bool = false
    ) {
        guard CLLocationCoordinate2DIsValid(origin), abs(origin.latitude) > 0.001 || abs(origin.longitude) > 0.001 else {
            return
        }

        // If Tesla sent a destination name without LatLong, resolve it near the vehicle once via MKLocalSearch.
        if destinationCoordinate == nil {
            let trimmed = destinationName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "车机导航目的地" else { return }
            if let cached = geocodedCache[trimmed] {
                syncRoute(from: origin, destinationCoordinate: cached, destinationName: trimmed, force: force)
                return
            }
            if !force && Date().timeIntervalSince(lastFailedAt) < 8 {
                return
            }
            geocodeDestinationName(trimmed, near: origin)
            return
        }

        guard let dest = destinationCoordinate, CLLocationCoordinate2DIsValid(dest) else { return }

        // Always update the live next-turn cue along our existing route before deciding whether to recalculate.
        if let route = currentRoute, !force {
            let cue = computeNextTurnCue(from: origin, along: route)
            let offRouteMeters = distanceMetersFromPolyline(origin, polyline: route.polyline)
            let destMoved = activeDestinationCoord.map { Self.distanceMeters($0, dest) > 60 } ?? true
            let nameChanged = !destinationName.isEmpty && destinationName != activeDestinationName

            if !destMoved && !nameChanged && offRouteMeters < 140 {
                onRouteUpdated?(route, dest, cue, nil)
                return
            }

            // Off-route recalculation cooldown (15s) to stay well under Apple MKDirections rate limits
            if !destMoved && !nameChanged && Date().timeIntervalSince(lastCalculatedAt) < 15 {
                onRouteUpdated?(route, dest, cue, nil)
                return
            }
        }

        if !force {
            guard !isCalculatingRoute else { return }
            if currentRoute == nil && Date().timeIntervalSince(lastFailedAt) < 8 {
                return
            }
        }

        calculateDrivingRoute(from: origin, to: dest, destinationName: destinationName)
    }

    public func clearRoute() {
        routeGeneration &+= 1
        activeDirections?.cancel()
        activeDirections = nil
        currentRoute = nil
        activeDestinationCoord = nil
        activeDestinationName = ""
        isCalculatingRoute = false
        lastCalculatedAt = .distantPast
        lastFailedAt = .distantPast
        onRouteUpdated?(nil, nil, nil, nil)
    }

    private func geocodeDestinationName(_ name: String, near origin: CLLocationCoordinate2D) {
        guard !isCalculatingRoute else { return }
        routeGeneration &+= 1
        let gen = routeGeneration
        isCalculatingRoute = true

        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = name
        req.region = MKCoordinateRegion(center: origin, latitudinalMeters: 80_000, longitudinalMeters: 80_000)

        Task {
            let response = try? await MKLocalSearch(request: req).start()
            guard self.routeGeneration == gen else { return }
            self.isCalculatingRoute = false
            if let coord = response?.mapItems.first?.placemark.coordinate {
                self.geocodedCache[name] = coord
                self.calculateDrivingRoute(from: origin, to: coord, destinationName: name)
            } else {
                self.lastFailedAt = Date()
            }
        }
    }

    private func calculateDrivingRoute(
        from origin: CLLocationCoordinate2D,
        to dest: CLLocationCoordinate2D,
        destinationName: String
    ) {
        // Sanity check: do not try to drive > 4,500 km across oceans if stale coordinates somehow arrive
        let straightKm = Self.distanceMeters(origin, dest) / 1000.0
        guard straightKm < 4500 else {
            lastFailedAt = Date()
            onRouteUpdated?(nil, dest, nil, "定位与目的地跨区过远，等待 GPS 同步")
            return
        }

        routeGeneration &+= 1
        let gen = routeGeneration
        activeDirections?.cancel()
        isCalculatingRoute = true
        activeDestinationCoord = dest
        activeDestinationName = destinationName

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: dest))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        activeDirections = directions

        Task {
            do {
                let response = try await directions.calculate()
                guard self.routeGeneration == gen else { return }
                self.isCalculatingRoute = false
                if let route = response.routes.first {
                    self.currentRoute = route
                    self.lastCalculatedAt = Date()
                    let cue = self.computeNextTurnCue(from: origin, along: route)
                    self.onRouteUpdated?(route, dest, cue, nil)
                } else {
                    self.lastFailedAt = Date()
                    self.onRouteUpdated?(nil, dest, nil, "未找到驾车路线")
                }
            } catch {
                guard self.routeGeneration == gen else { return }
                self.isCalculatingRoute = false
                self.lastFailedAt = Date()
                // Keep previous route if we had one; otherwise notify cleanly so map draws dashed guide
                self.onRouteUpdated?(self.currentRoute, dest, nil, "算路暂不可用（将自动重试）")
            }
        }
    }

    private func computeNextTurnCue(from origin: CLLocationCoordinate2D, along route: MKRoute) -> NextTurnCue? {
        let steps = route.steps
        guard !steps.isEmpty else { return nil }

        // 1. Locate the road segment we are currently on so passed turns behind us are never selected.
        var currentIdx = 0
        var minSegDist = Double.greatestFiniteMagnitude
        for (idx, step) in steps.enumerated() where step.polyline.pointCount > 0 {
            let d = distanceMetersFromPolyline(origin, polyline: step.polyline)
            if d < minSegDist {
                minSegDist = d
                currentIdx = idx
            }
        }

        // 2. Pick the first upcoming step strictly ahead with non-empty maneuver instructions.
        let originLoc = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
        if currentIdx + 1 < steps.count {
            for idx in (currentIdx + 1)..<steps.count {
                let step = steps[idx]
                guard !step.instructions.isEmpty, step.polyline.pointCount > 0 else { continue }
                let startCoord = step.polyline.points()[0].coordinate
                let dist = originLoc.distance(from: CLLocation(latitude: startCoord.latitude, longitude: startCoord.longitude))
                return NextTurnCue(instruction: step.instructions, distanceMeters: dist)
            }
        }

        // 3. Final leg: show the current/last non-empty instruction with distance to its endpoint.
        if let lastStep = steps.last(where: { !$0.instructions.isEmpty && $0.polyline.pointCount > 0 }) {
            let pts = lastStep.polyline.points()
            let endCoord = pts[lastStep.polyline.pointCount - 1].coordinate
            let dist = originLoc.distance(from: CLLocation(latitude: endCoord.latitude, longitude: endCoord.longitude))
            return NextTurnCue(instruction: lastStep.instructions, distanceMeters: dist)
        }
        return nil
    }

    private func distanceMetersFromPolyline(_ coord: CLLocationCoordinate2D, polyline: MKPolyline) -> Double {
        let count = polyline.pointCount
        guard count > 0 else { return 0 }
        let target = MKMapPoint(coord)
        let pts = polyline.points()
        let strideStep = max(1, count / 120) // Fast sampling for long highway routes
        var minMeters = Double.greatestFiniteMagnitude
        var i = 0
        while i < count {
            let d = target.distance(to: pts[i])
            if d < minMeters { minMeters = d }
            i += strideStep
        }
        let lastD = target.distance(to: pts[count - 1])
        return min(minMeters, lastD)
    }

    private static func distanceMeters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}

extension LocationHeadingProvider: CLLocationManagerDelegate {
    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                manager.startUpdatingLocation()
                manager.startUpdatingHeading()
            }
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 150 else { return }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        // Use GPS course when actually moving (> 5 km/h); otherwise -1 keeps current/compass heading steady
        let course = (loc.speed >= 1.4 && loc.course >= 0) ? loc.course : -1
        Task { @MainActor in
            onLocationUpdate?(lat, lon, course)
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0, newHeading.trueHeading >= 0 else { return }
        let heading = newHeading.trueHeading
        Task { @MainActor in
            if let loc = manager.location, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 150, loc.speed < 1.4 {
                onLocationUpdate?(loc.coordinate.latitude, loc.coordinate.longitude, heading)
            }
        }
    }
}
