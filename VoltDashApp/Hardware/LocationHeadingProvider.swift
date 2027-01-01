import Foundation
import CoreLocation
import MapKit

/// Smooth 60Hz iOS CoreLocation provider + MapKit route builder for Tesla synced navigation destinations.
/// Strictly read-only — never sends destinations back to the Tesla center console.
@MainActor
public final class LocationHeadingProvider: NSObject {
    private let manager = CLLocationManager()
    private var lastRouteDestinationKey: String = ""

    public var onLocationUpdate: ((Double, Double, Double) -> Void)?
    public var onRouteCalculated: ((MKRoute?) -> Void)?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
    }

    public func requestAndStart() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    public func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Computes an Apple MapKit driving route preview from the vehicle's current coordinates
    /// to the active destination synced from Tesla BLE `DriveState`.
    public func refreshRouteIfNeeded(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        destinationName: String
    ) {
        let key = String(format: "%.3f,%.3f->%.3f,%.3f:%@", origin.latitude, origin.longitude, destination.latitude, destination.longitude, destinationName)
        guard key != lastRouteDestinationKey else { return }
        lastRouteDestinationKey = key

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = .automobile

        Task {
            let directions = MKDirections(request: request)
            let response = try? await directions.calculate()
            self.onRouteCalculated?(response?.routes.first)
        }
    }

    public func clearRoute() {
        lastRouteDestinationKey = ""
        onRouteCalculated?(nil)
    }
}

extension LocationHeadingProvider: CLLocationManagerDelegate {
    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        let course = loc.course >= 0 ? loc.course : -1
        Task { @MainActor in
            onLocationUpdate?(lat, lon, course)
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.trueHeading >= 0 else { return }
        let heading = newHeading.trueHeading
        Task { @MainActor in
            if let loc = manager.location {
                onLocationUpdate?(loc.coordinate.latitude, loc.coordinate.longitude, heading)
            }
        }
    }
}
