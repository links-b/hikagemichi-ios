import SwiftUI
import UIKit

/// 同梱写真の読み込み。地図の丸マーカー（UIKit）と詳細（SwiftUI）の両方から同じ物を引く。
/// ネットは使わない（`Resources/photos/` の11枚）。一度読んだ分はそのまま持つので、
/// 丸マーカーを描くときに毎回デコードしない。
enum SpotImageStore {
    nonisolated(unsafe) private static var cache: [String: UIImage] = [:]

    /// `courses.json` の `spots[].photo`（例 `tokyo-tower.jpg`）から同梱画像を引く。
    /// 無ければ nil（空の画像で埋めない＝丸の番号フォールバックは呼ぶ側の仕事）。
    static func image(_ name: String?) -> UIImage? {
        guard let name, !name.isEmpty else { return nil }
        if let hit = cache[name] { return hit }
        let stem = (name as NSString).deletingPathExtension
        var found = UIImage(named: name) ?? UIImage(named: stem)
        if found == nil {
            for ext in ["jpg", "jpeg", "png"] {
                guard let url = Bundle.main.url(forResource: stem, withExtension: ext, subdirectory: "Photos")
                        ?? Bundle.main.url(forResource: stem, withExtension: ext),
                      let data = try? Data(contentsOf: url),
                      let img = UIImage(data: data) else { continue }
                found = img
                break
            }
        }
        if let found { cache[name] = found }
        return found
    }

    /// 写真のクレジット（Wikimedia Commons 由来）。`CreditsView` と同じ情報源。
    static func credit(_ name: String?) -> PhotoCredit? {
        guard let name, !name.isEmpty else { return nil }
        let stem = (name as NSString).deletingPathExtension
        let credits = CourseRepository.shared.photoCredits
        return credits[stem] ?? credits[name]
    }
}

/// 地図の丸をタップした時に出る、写真が全体に広がる詳細。
///
/// 出し方は `MapScreen` 側。押した丸の位置を `anchor` として受け取り、そこから
/// spring で広がる（`matchedGeometryEffect` は MapKit の UIView をまたげないので、
/// 位置を単位座標で渡して `scaleEffect` の起点にしている）。
struct SpotDetailView: View {
    let course: Course
    /// いま出しているスポット（左右スワイプで動く）
    @Binding var index: Int
    /// 押した丸の画面上の位置（0〜1）。ここから広がる
    let anchor: UnitPoint
    let onClose: () -> Void

    @State private var shown = false
    @State private var drag: CGSize = .zero

    private var spot: Spot? {
        course.spots.indices.contains(index) ? course.spots[index] : nil
    }

    /// 出発地点のように説明が無いスポットでは、コースの紹介文で埋める（白紙にしない）
    private var note: String? {
        if let n = spot?.note, !n.isEmpty { return n }
        return index == 0 ? course.summary : nil
    }

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 1 : 0).ignoresSafeArea()
            if let spot {
                photoLayer(spot)
                    .overlay(alignment: .bottom) { caption(spot) }
            }
            closeButton
        }
        .scaleEffect(shown ? 1 : 0.06, anchor: anchor)
        .opacity(shown ? 1 : 0)
        .offset(y: max(0, drag.height))
        .scaleEffect(1 - min(0.12, max(0, drag.height) / 2200))
        .gesture(swipe)
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { shown = true } }
        .statusBarHidden(true)
    }

    // MARK: - 中身

    @ViewBuilder
    private func photoLayer(_ spot: Spot) -> some View {
        GeometryReader { geo in
            ZStack {
                if let img = SpotImageStore.image(spot.photo) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    // 写真が無いスポットでも崩さない（黒地に番号だけ）
                    ZStack {
                        Color(white: 0.12)
                        Text("\(index + 1)")
                            .font(.system(size: 96, weight: .heavy))
                            .foregroundStyle(Color(white: 0.34))
                    }
                }
                LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.82)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .id(spot.id)                      // 送った時に写真を切り替える
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    private func caption(_ spot: Spot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(index + 1) / \(course.spots.count)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white.opacity(0.75))
            Text(spot.name)
                .font(.title.bold())
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(Fmt.minutes(course.walkMinutes(to: spot)))・\(Fmt.meters(course.distanceAlongRoute(to: spot)))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
            if let note, !note.isEmpty {
                Text(note)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.95))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let credit = SpotImageStore.credit(spot.photo) {
                // 権利表示は落とさない（CreditsView と同じ photo_credits を出す）
                Text("写真: \(credit.author ?? "作者不明") / \(credit.license ?? "ライセンス不明")（Wikimedia Commons）")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 46)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var closeButton: some View {
        VStack {
            HStack {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(.black.opacity(0.42), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                }
                .accessibilityLabel("地図に戻る")
                Spacer()
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
    }

    // MARK: - 指

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in drag = v.translation }
            .onEnded { v in
                let h = v.translation.width, dy = v.translation.height
                if dy > 110 && abs(h) < 90 { close(); return }
                if h < -70, index + 1 < course.spots.count {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { index += 1 }
                } else if h > 70, index > 0 {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { index -= 1 }
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { drag = .zero }
            }
    }

    private func close() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            shown = false
            drag = .zero
        }
        // 閉じるアニメーションを見せてから cover を畳む（即 false にすると縮まずに消える）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { onClose() }
    }
}
