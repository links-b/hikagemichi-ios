import Foundation
import CoreLocation

/// AWS の地点検索結果。
struct PlaceHit: Identifiable, Hashable {
    let name: String
    /// 種別（`category` / `place_type`）。無ければ空
    let kind: String
    /// 所属（住所など）
    let facility: String?
    let coordinate: CLLocationCoordinate2D
    let distanceM: Double?

    var id: String { "\(name)-\(coordinate.latitude)-\(coordinate.longitude)" }

    static func == (l: PlaceHit, r: PlaceHit) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// 画面の2行目。「カフェ・東京都港区…・320m」
    var detailLine: String {
        var parts: [String] = []
        if !kind.isEmpty { parts.append(kind) }
        if let facility, !facility.isEmpty, facility != name { parts.append(facility) }
        if let d = distanceM { parts.append(Fmt.meters(d)) }
        return parts.joined(separator: "・")
    }
}
