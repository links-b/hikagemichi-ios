import Foundation
import CoreLocation

/// 現在地。取れないときは会場（麻布台ヒルズ）を使う。
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// 会場。シミュレータで位置が出ないときの既定値でもある。
    static let venue = CLLocationCoordinate2D(latitude: 35.6626, longitude: 139.7414)

    @Published var coordinate: CLLocationCoordinate2D = LocationProvider.venue
    @Published var isReal = false

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    func start() {
        // デモ・スクリーンショット時は許可ダイアログを出さず、会場の座標で動かす
        if ProcessInfo.processInfo.arguments.contains("-autocourse") { return }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let last = locs.last else { return }
        coordinate = last.coordinate
        isReal = true
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        print("[LocationProvider] 位置が取れません（会場の座標で続けます）: \(error.localizedDescription)")
    }
}
