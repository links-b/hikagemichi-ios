import Foundation
import MapKit
import CoreLocation

/// 影の計算を 1 本の列に並べる係。
///
/// 時刻スライダーは 15 分刻みで 56 段あり、ドラッグ中は毎段で `onChange` が飛んでくる。
/// 段ごとに `Task.detached` を起こすと計算が何本も並走して、
/// どれも終わらないまま指が重くなる。ここでは
///  - 走っているのは常に 1 本だけ
///  - 待っている注文は最後の 1 件だけ残す（途中の段は捨てる）
/// にしているので、指を速く動かしても最後の位置の影が必ず出る。
@MainActor
final class ShadowModel: ObservableObject {
    @Published private(set) var field: ShadowEngine.Field? = nil
    /// 直近の計算にかかった時間（ms）。画面には出さないが計測で使う。
    @Published private(set) var lastComputeMs: Double = 0

    private let queue = DispatchQueue(label: "tech.gashin.hikagemichi.shadow", qos: .userInitiated)
    private var pending: (rect: MKMapRect, date: Date, center: CLLocationCoordinate2D)?
    private var running = false
    private var appliedSignature = ""
    private var firstFieldLogged = false

    func request(rect: MKMapRect, date: Date, center: CLLocationCoordinate2D) {
        guard rect.width > 0, !rect.isNull else { return }
        pending = (rect, date, center)
        pump()
    }

    private func pump() {
        guard !running, let job = pending else { return }
        pending = nil
        running = true
        queue.async { [weak self] in
            // 建物はこの列（バックグラウンド）で初回に読む。main を止めない。
            guard let store = CourseRepository.shared.buildingStore else {
                Task { @MainActor in self?.running = false }
                return
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            let f = ShadowEngine.field(store: store, visible: job.rect, date: job.date,
                                       latitude: job.center.latitude,
                                       longitude: job.center.longitude)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            Task { @MainActor in
                guard let self else { return }
                self.running = false
                self.lastComputeMs = ms
                if f.signature != self.appliedSignature {
                    self.appliedSignature = f.signature
                    self.field = f
                    Perf.log(String(format: "影 %.1fms (%d棟 alt=%.1f°)",
                                    ms, f.buildingCount, f.sun.altitudeDeg))
                    if !self.firstFieldLogged {
                        self.firstFieldLogged = true
                        Perf.log(String(format: "起動→地図に影が出るまで %.0fms",
                                        (CFAbsoluteTimeGetCurrent() - Launch.start) * 1000))
                    }
                }
                self.pump()
            }
        }
    }
}

/// 起動の基準時刻（プロセスが始まった時刻）。@main の init より前も含めて測る。
enum Launch {
    static let start: CFAbsoluteTime = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0, info.kp_proc.p_starttime.tv_sec > 0 {
            let tv = info.kp_proc.p_starttime
            let unix = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
            // CFAbsoluteTime は 2001-01-01 からの秒なので、unix 時刻から差を引く
            return unix - kCFAbsoluteTimeIntervalSince1970
        }
        return CFAbsoluteTimeGetCurrent()
    }()
}

extension MKMapRect {
    /// `MKCoordinateRegion` から矩形を作る（標準にこの初期化子は無い）
    init(region: MKCoordinateRegion) {
        let nw = MKMapPoint(CLLocationCoordinate2D(
            latitude: region.center.latitude + region.span.latitudeDelta / 2,
            longitude: region.center.longitude - region.span.longitudeDelta / 2))
        let se = MKMapPoint(CLLocationCoordinate2D(
            latitude: region.center.latitude - region.span.latitudeDelta / 2,
            longitude: region.center.longitude + region.span.longitudeDelta / 2))
        self = MKMapRect(x: min(nw.x, se.x), y: min(nw.y, se.y),
                         width: abs(se.x - nw.x), height: abs(se.y - nw.y))
    }
}
