import Foundation
import CoreLocation

/// Core Location が取得した現在地。
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// 地図の初期表示中心。
    static let venue = CLLocationCoordinate2D(latitude: 35.6626, longitude: 139.7414)

    @Published private(set) var coordinate: CLLocationCoordinate2D?
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 35
    }

    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(manager)
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        let location = locs.last { $0.horizontalAccuracy >= 0 && CLLocationCoordinate2DIsValid($0.coordinate) }
        coordinate = location?.coordinate
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        authorizationStatus = m.authorizationStatus
        switch authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            m.startUpdatingLocation()
        case .notDetermined, .denied, .restricted:
            m.stopUpdatingLocation()
            coordinate = nil
        @unknown default:
            m.stopUpdatingLocation()
            coordinate = nil
        }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        coordinate = nil
    }
}
