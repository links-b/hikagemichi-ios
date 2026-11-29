# ヒカゲミチ（iOS アプリ）

現在地から、**日陰をつないだ散歩コース**を提案する iOS アプリ。
LINKS:POWER of DATA x DATA 2026ハッカソンイベント（2026-11-29）。

## 動かす

```bash
xcodegen generate
xcb -project Hikagemichi.xcodeproj -scheme Hikagemichi -sdk iphonesimulator \
    -destination "platform=iOS Simulator,id=$(cat .simdevice)" -derivedDataPath build build
xcrun simctl install  $(cat .simdevice) build/Build/Products/Debug-iphonesimulator/Hikagemichi.app
xcrun simctl location  $(cat .simdevice) set 35.6626,139.7414     # 会場（麻布台ヒルズ）
xcrun simctl launch    $(cat .simdevice) tech.gashin.hikagemichi
```

**ビルドは必ず `xcb` 経由**（Mac 全体で同時に1本）。素の `xcodebuild` はフックが止める。

通しで触って各状態を撮るには UI テスト:

```bash
xcb ... -derivedDataPath build test       # 押す→送る→スライダー→出典 まで通る
```

画像は `.xcresult` の添付から `shots/` に出す（`07-credits.png` まで7枚）。

## 画面

1. 全画面の地図（MapKit・白ベース）。起動すると現在地
2. 下に「散歩コースを提案」。押すと近くのコースが1本選ばれ、青い線で引かれる
3. スポットにピン、カードを横スワイプ（写真・名前・説明・そこまでの距離と分）
4. 上部にコースの合計（距離・所要・**その時刻の日陰率**）
5. 時刻スライダーを動かすと**建物の影が動く**（グレーの濃淡のみ）

彩度のある色は **ルート（青 #1a56ff）・現在地・選択中のスポット** の3つだけ。
POI は `pointOfInterestFilter = .excludingAll` で全部落とし、`emphasisStyle: .muted` で無彩色にしている。
Dynamic Type 対応、全要素に VoiceOver ラベル。

## データの出どころは三段構え（崩さない）

| 段 | 相手 | いつ使うか | 入口 |
|---|---|---|---|
| 1 | チームの Regional API（EC2・mTLS） | 端末に**クライアント証明書がある時だけ** | `Sources/RegionalAPI.swift` / `RegionalPlanner.swift` |
| 2 | 自前の AWS Lambda Function URL | 証明書が無い・つながらない・2.5秒で返らない | `Sources/API.swift` |
| 3 | 同梱 `Resources/courses.json` | オフライン | `Sources/CourseRepository.swift` |

第一候補 `https://regional-api.test` は**私設CAの `.test` ホスト名**で、
①クライアント証明書 ②私設ルートCAの信頼 ③DNS 解決 ④送信元IPの許可 の
**4つが揃わないと一切つながらない**。会場で揃う保証が無いので、
**証明書が入った瞬間に本番へ切り替わり、無ければ黙って第二候補へ落ちる**形にしてある。
`ATS は有効のまま`・証明書検証の無効化・`.test` 用の独自 TrustEvaluator は**書いていない**。
証明書と鍵は repo に入れない（Keychain の `kSecClassIdentity`・ラベル
`tech.gashin.hikagemichi.regional` から引く）。

Regional API で使っているのは4つだけ:
`GET /v1/routes/walking?...&profile=shade[&slot=]`（コースのスポット間を1脚ずつ・GeoJSON は**経度,緯度**の順）/
`GET /v1/snapshots` / `GET /v1/samples`（線の塗り分け・**1回16点・最大4回=64点まで**、ラスタ全体は落とさない）/
`GET /v1/places/search`。

## 罠（次に同じ壁で溶かさないため）

- **`URLComponents` は `+` を素通しする。** `at=2026-11-29T15:00:00+09:00` をそのまま載せると
  サーバ側で `+` が空白になり **400**。`%2B` に自分で置き換えること（`API.coursesURL`）。
- **API のデータが古い配信のまま残ることがある。** 同じ `id` でも中身が別物のことがあり、
  素直に上書きすると手元の新しいコースが壊れる。`Course.describesSameRoute(as:)` で
  **距離と点の数が一致したコースだけ**日陰の値を受け取る（`CourseRepository.merge`）。
- **`ScrollView(.horizontal)` は縦に伸びる。** カードが画面の真ん中に浮いた。`.frame(height:)` で止める。
- **カードの横幅は `.padding` でなく `.safeAreaPadding`。** `containerRelativeFrame` と併用すると
  内側の padding ぶん右にはみ出す。
- **コースを選んだ直後にスポット1番へ寄せると、全体を入れた画角が潰れる。** 選択の反映と
  地図の中心移動を分け、コース切替時は中心を動かさない。
- **MapKit の `.muted` だけでは POI の色は消えない。** `MKMapView` と `MKStandardMapConfiguration`
  の**両方**に `pointOfInterestFilter = .excludingAll` を入れる。
- **シミュレータの位置情報ダイアログは出たまま残る。** 共有のシミュレータを使うと前の
  ダイアログが被る。この repo は `.simdevice` に専用機の UDID を持っている。
- **太陽高度が 5° を切ったら率を出さない。** 日没前後はどこも日陰で 100% になり、数字に意味が無い。
- **`selection_state` が `compared` 以外なら日陰率を断言しない。** `no_daylight` /
  `insufficient_data` / `no_comparable_alternative` / `sample_budget_exceeded` の時は
  「このデータでは比べられませんでした」と出す。**0% と表示しない**
  （`metrics.coverage_fraction["solar"] < 0.8` も同じ扱い）。
- **WAF が 60秒・同一IPあたり約100リクエスト。** 時刻スライダーは**指を離した時だけ**投げ、
  ドラッグ中は手元の計算で描く（`Slider(..., onEditingChanged:)`）。
- **`503 walking_route_busy` だけ、示された遅延のあと1回だけ再試行する。** 連打しない。
- **「日陰」と言い切らない。** 原意は**直達日射が少ない**（雲の減衰も含む）。画面に一文入れてある。

## 影の計算

- 画面の影（グレー）は**手元の計算**。建物の底面を太陽の反対側へ `高さ ÷ tan(太陽高度)` だけ
  押し出し、凸包を取って `MKPolygon` にする（`ShadowEngine`）。太陽位置は NOAA の式（`SolarPosition`）。
  同梱の `buildings.json` は 188 棟なので、**あくまで即時のあたり**。
- ルートの**日向／日陰の塗り分けと日陰率は API 側**（PLATEAU LOD2 の実測高さ・約8万棟）が正。
  スライダーを動かすと手元の影がすぐ動き、0.45 秒後に API の実測で上書きされる。

## 出典

アプリ内「ⓘ」→ 出典・クレジットに全部出している（運営の必須要件）。
LINKS:POWER of DATA x DATA 2026ハッカソンイベント／国土交通省 Project LINKS／
国土交通省 PLATEAU／© OpenStreetMap contributors（ODbL 1.0）／Valhalla／
写真は Wikimedia Commons（作者とライセンスを全件表示）。

## やっていないこと

- App Clip 化（UI は1つの Scene に閉じてあるので後から足せる）
- 影の計算を手元でも PLATEAU 8万棟でやること（同梱は 188 棟のまま）
- Regional API の実機確認（証明書が無いので**第二候補に落ちる経路しか通していない**）
