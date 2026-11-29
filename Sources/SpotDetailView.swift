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

    private var spot: Spot? {
        course.spots.indices.contains(index) ? course.spots[index] : nil
    }

    /// 出発地点のように説明が無いスポットでは、コースの紹介文で埋める（白紙にしない）
    private var note: String? {
        if let n = spot?.note, !n.isEmpty { return n }
        return index == 0 ? course.summary : nil
    }

    var body: some View {
        // **上が写真・下が白地に文字**の2段で固定する。以前は写真を全面に敷いて
        // 文字をその上に重ね、指の動きに合わせて全体を動かしていたので、
        // 送るたびに文字の出る位置が変わって落ち着かなかった。
        // 写真の高さは画面の 52% で固定し、文字は白地の上端から始める。
        VStack(spacing: 0) {
            photo
            info
        }
        .background(Color.white)
        .ignoresSafeArea()
        .scaleEffect(shown ? 1 : 0.06, anchor: anchor)
        .opacity(shown ? 1 : 0)
        .overlay(alignment: .topLeading) { closeButton }
        .gesture(swipe)
        .onAppear { withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { shown = true } }
        .statusBarHidden(true)
    }

    // MARK: - 中身

    @ViewBuilder
    private var photo: some View {
        GeometryReader { geo in
            Group {
                if let img = SpotImageStore.image(spot?.photo) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    // 写真が無いスポットでも崩さない（灰地に番号だけ）
                    ZStack {
                        Color(white: 0.90)
                        Text("\(index + 1)")
                            .font(.system(size: 96, weight: .heavy))
                            .foregroundStyle(Color(white: 0.62))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .id(spot?.id ?? "none")
        }
        .frame(height: UIScreen.main.bounds.height * 0.52)
        .clipped()
        .accessibilityHidden(true)
    }

    /// 白地の文字。**行の並びは常に同じ順**（番号・名前・所要・説明・写真の出典）で、
    /// 上端から積む。無い項目があっても下の行が上にずれないよう、上揃えのまま余らせる。
    @ViewBuilder
    private var info: some View {
        if let spot {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(index + 1) / \(course.spots.count)")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.inkSecondary)
                    Text(spot.name)
                        .font(.title2.bold())
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(Fmt.minutes(course.walkMinutes(to: spot)))・\(Fmt.meters(course.distanceAlongRoute(to: spot)))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.inkSecondary)
                    if let note, !note.isEmpty {
                        Text(note)
                            .font(.body)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let credit = SpotImageStore.credit(spot.photo) {
                        // 権利表示は落とさない（CreditsView と同じ photo_credits を出す）
                        Text("写真: \(credit.author ?? "作者不明") / \(credit.license ?? "ライセンス不明")（Wikimedia Commons）")
                            .font(.caption)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 34)
                .accessibilityElement(children: .combine)
            }
            .background(Color.white)
        }
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "chevron.left")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(.black.opacity(0.42), in: Circle())
        }
        .accessibilityLabel("地図に戻る")
        .padding(.horizontal, 14)
        .padding(.top, 54)
    }

    // MARK: - 指

    /// 指で動かしても**画面は動かさない**（動かすと文字の位置が毎回変わる）。
    /// 離した時に、送る／戻す／閉じる のどれかに決める。
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { v in
                let h = v.translation.width, dy = v.translation.height
                if dy > 110 && abs(h) < 90 { close(); return }
                if h < -70, index + 1 < course.spots.count { index += 1 }
                else if h > 70, index > 0 { index -= 1 }
            }
    }

    private func close() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { shown = false }
        // 閉じるアニメーションを見せてから cover を畳む（即 false にすると縮まずに消える）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { onClose() }
    }
}
