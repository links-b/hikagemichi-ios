import Foundation
import CoreLocation

/// 目的地の候補1件。本番 API（`/v1/places/search`）でも同梱データでも同じ形にして返す。
struct PlaceHit: Identifiable, Hashable {
    let name: String
    /// 種別（「カフェ」「駅」など）。無ければ空
    let kind: String
    /// 所属（館内の店なら施設名）
    let facility: String?
    let coordinate: CLLocationCoordinate2D
    /// 現在地からの直線距離（m）。基準点が無ければ nil
    var distanceM: Double?
    /// どこから来た候補か
    let origin: Origin

    enum Origin: String {
        case regional   // チームの本番 API
        case bundled    // 端末に同梱したデータ
        var label: String { self == .regional ? "チームAPI" : "端末のデータ" }
    }

    var id: String { "\(origin.rawValue)-\(name)-\(coordinate.latitude)-\(coordinate.longitude)" }

    static func == (l: PlaceHit, r: PlaceHit) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// 画面の2行目。「カフェ・麻布台ヒルズ・320m」
    var detailLine: String {
        var parts: [String] = []
        if !kind.isEmpty { parts.append(kind) }
        if let facility, !facility.isEmpty, facility != name { parts.append(facility) }
        if let d = distanceM { parts.append(Fmt.meters(d)) }
        return parts.joined(separator: "・")
    }
}

/// 同梱データのオフライン地点検索。
///
/// 6,263 件（麻布台の台帳 165・館内の店舗 459・OSM の名前つき 5,639）を
/// **毎回の線形全探索にしない**。読み込み時に 2-gram の転置索引を1回だけ作り、
/// 検索は「クエリの 2-gram の postings の積 → 正規化文字列の contains で確認」の順。
/// 実測は README の「性能」に出した。
///
/// 正規化は `tools/build_places.py` の `norm()` と**一字一句同じ規則**。
/// 片方だけ直すと検索が黙って0件になる（残す字を直に並べてある。`isLetter` 等は使わない）。
final class PlaceIndex {
    static let shared = PlaceIndex()

    struct Entry {
        let name: String
        let key: String          // 正規化済みの検索キー
        let kind: String
        let facility: String?
        let lat: Double
        let lon: Double
        let weight: Int          // 3=台帳 2=館内の店 1=OSM
    }

    private var entries: [Entry] = []
    /// 2-gram → entries の添字
    private var postings: [String: [Int32]] = [:]
    private(set) var loadMs: Double = 0
    private(set) var indexMs: Double = 0
    private var loaded = false
    private let lock = NSLock()

    var count: Int { entries.count }

    // MARK: - 読み込み

    private struct File: Decodable {
        struct Row: Decodable {
            let n: String
            let s: String
            let k: String?
            let f: String?
            let la: Double
            let lo: Double
            let w: Int
        }
        let entries: [Row]
        let count: Int?
        let generated_at: String?
    }

    /// 1回だけ読む。**main では呼ばない**（716KB の JSON で約 30ms + 索引）。
    func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let url = Bundle.main.url(forResource: "places_local", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            print("[PlaceIndex] places_local.json が読めません（検索は本番 API だけになります）")
            return
        }
        entries = file.entries.map {
            Entry(name: $0.n, key: $0.s, kind: $0.k ?? "", facility: $0.f,
                  lat: $0.la, lon: $0.lo, weight: $0.w)
        }
        loadMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        let t1 = CFAbsoluteTimeGetCurrent()
        var table = [String: [Int32]](minimumCapacity: entries.count * 4)
        for (i, e) in entries.enumerated() {
            for g in Self.bigrams(e.key) {
                table[g, default: []].append(Int32(i))
            }
        }
        postings = table
        indexMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        Perf.log(String(format: "地点索引 %d件 読み込み %.1fms / 2-gram索引 %.1fms（%d語）",
                        entries.count, loadMs, indexMs, postings.count))
    }

    // MARK: - 正規化（build_places.py の norm() と同じ）

    static func normalize(_ s: String) -> String {
        let folded = s.precomposedStringWithCompatibilityMapping.lowercased()
        var out = String()
        out.reserveCapacity(folded.count)
        for u in folded.unicodeScalars {
            let v = u.value
            if v >= 0x30A1 && v <= 0x30F6 {                      // カタカナ → ひらがな
                out.unicodeScalars.append(Unicode.Scalar(v - 0x60)!)
            } else if v >= 0x3041 && v <= 0x3096 {               // ひらがな
                out.unicodeScalars.append(u)
            } else if (v >= 0x4E00 && v <= 0x9FFF) || v == 0x3005 {  // 漢字・々
                out.unicodeScalars.append(u)
            } else if v == 0x30FC {                              // 長音符
                out.unicodeScalars.append(u)
            } else if (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x7A) {   // 0-9 a-z
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    private static func bigrams(_ s: String) -> [String] {
        let a = Array(s)
        guard a.count >= 2 else { return a.isEmpty ? [] : [String(a[0])] }
        var out: [String] = []
        out.reserveCapacity(a.count - 1)
        for i in 0..<(a.count - 1) { out.append(String(a[i...(i + 1)])) }
        return out
    }

    // MARK: - 検索

    /// 名前・よみ・別名・施設名の部分一致。近い順（同じくらいなら台帳 > 館内の店 > OSM）。
    func search(_ raw: String, near: CLLocationCoordinate2D?, limit: Int = 20) -> [PlaceHit] {
        loadIfNeeded()
        let q = Self.normalize(raw)
        guard !q.isEmpty, !entries.isEmpty else { return [] }

        // 候補を絞る
        var candidates: [Int32]
        let grams = Self.bigrams(q)
        if q.count == 1 {
            // 1文字は 2-gram が作れない。この時だけ全件（6千件なので実測 2ms 弱）
            candidates = (0..<Int32(entries.count)).map { $0 }
        } else {
            // いちばん珍しい 2-gram から始めて積を取る
            let lists = grams.map { postings[$0] ?? [] }
            guard let smallest = lists.min(by: { $0.count < $1.count }), !smallest.isEmpty else { return [] }
            var set = Set(smallest)
            for l in lists where l.count != smallest.count {
                if set.isEmpty { break }
                set.formIntersection(l)
            }
            candidates = Array(set)
        }

        struct Scored { let hit: PlaceHit; let score: Double }
        var scored: [Scored] = []
        scored.reserveCapacity(min(candidates.count, 256))
        for idx in candidates {
            let e = entries[Int(idx)]
            guard let r = e.key.range(of: q) else { continue }   // 2-gram は誤爆するので必ず確認
            var d: Double? = nil
            if let near {
                d = CourseRepository.meters(near.latitude, near.longitude, e.lat, e.lon)
            }
            // 先頭一致を強く、台帳のものを少し強く、近いものを強く
            let headBonus = (r.lowerBound == e.key.startIndex) ? 400.0 : 0
            let exact = (e.key == q) ? 900.0 : 0
            let near0 = (d == nil) ? 0 : max(0, 1200 - (d! / 2))
            scored.append(Scored(hit: PlaceHit(name: e.name, kind: e.kind, facility: e.facility,
                                               coordinate: .init(latitude: e.lat, longitude: e.lon),
                                               distanceM: d, origin: .bundled),
                                 score: exact + headBonus + near0 + Double(e.weight) * 120))
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.hit)
    }

    // MARK: - 性能の実測（`-benchsearch`）

    /// 「入力 → 候補が出るまで」の実測。索引を作らずに全件を回した場合も一緒に出して、
    /// 索引が効いているかを数字で見る（推測で直さないため）。
    func bench() {
        loadIfNeeded()
        let near = CLLocationCoordinate2D(latitude: 35.6626, longitude: 139.7414)
        let queries = ["六", "六本木", "ろっぽんぎ", "カフェ", "かふぇ", "麻布台ヒルズ",
                       "とらのもん", "セブン", "coffee", "東京タワー"]
        var indexed: [Double] = [], linear: [Double] = []
        for q in queries {
            let t0 = CFAbsoluteTimeGetCurrent()
            let hits = search(q, near: near, limit: 30)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            indexed.append(ms)

            // 比較用: 索引を使わない素朴な全件 contains
            let nq = Self.normalize(q)
            let t1 = CFAbsoluteTimeGetCurrent()
            var n = 0
            for e in entries where e.key.contains(nq) { n += 1 }
            linear.append((CFAbsoluteTimeGetCurrent() - t1) * 1000)
            Perf.log(String(format: "検索「%@」%.2fms %d件（全件走査なら %.2fms・%d件）",
                            q, ms, hits.count, linear.last ?? 0, n))
        }
        func stat(_ v: [Double]) -> String {
            let s = v.sorted()
            return String(format: "min %.2f / med %.2f / max %.2f ms", s[0], s[s.count/2], s[s.count-1])
        }
        Perf.log("検索（2-gram索引） " + stat(indexed))
        Perf.log("検索（全件走査）   " + stat(linear))
    }
}
