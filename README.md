# ヒカゲミチ（iOS アプリ）

LINKS:POWER of DATA x DATA 2026ハッカソンイベント（2026-11-29）の提出物。

**現在地でボタンを1つ押すと、その時刻の太陽位置で計算した「直達日射の少ない散歩コース」を
日陰率の高い順に出す iOS アプリ。** 会場は麻布台ヒルズ（35.6626, 139.7414）。
建物の高さと太陽の位置から影を作り、コースの線を日向／日陰で塗り分け、
時刻スライダーを動かすと影が動く。

<p>
  <img src="docs/shots/01-launch.jpg" width="200">
  <img src="docs/shots/02-course.jpg" width="200">
  <img src="docs/shots/03-card-swiped.jpg" width="200">
  <img src="docs/shots/04-evening.jpg" width="200">
</p>
<p>
  <img src="docs/shots/05-morning.jpg" width="200">
  <img src="docs/shots/06-another-course.jpg" width="200">
  <img src="docs/shots/07-credits.jpg" width="200">
</p>

左から 起動（現在地）／コース提案／カードを横スワイプ／夕方／朝／別のコース／出典。

## 画面

1. 全画面の地図（MapKit・白ベース）。起動すると現在地
2. 下に「散歩コースを提案」。押すと近くのコースが1本選ばれ、青い線で引かれる
3. スポットにピン、カードを横スワイプ（写真・名前・説明・そこまでの距離と分）
4. 上部にコースの合計（距離・所要・**その時刻の日陰率**）
5. 時刻スライダーを動かすと**建物の影が動く**（グレーの濃淡のみ）

彩度のある色は **ルート（青 #1a56ff）・現在地・選択中のスポット** の3つだけ。
POI は `pointOfInterestFilter = .excludingAll` で全部落とし、`emphasisStyle: .muted` で無彩色にしている。
Dynamic Type 対応、全要素に VoiceOver ラベル。

同梱のコースは麻布台・虎ノ門・麻布十番まわりの実コース4本
（東京タワー→増上寺／愛宕神社 出世の石段→虎ノ門／けやき坂→毛利庭園／麻布十番→仙台坂）。

## 動かし方

```bash
cd hikagemichi-ios
xcodegen generate                      # project.yml から Hikagemichi.xcodeproj を作る（.xcodeproj は commit しない）

SIM=$(cat .simdevice)                  # 専用シミュレータの UDID（機材固有・gitignored）
xcb -project Hikagemichi.xcodeproj -scheme Hikagemichi -sdk iphonesimulator \
    -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath build build

xcrun simctl install  $SIM build/Build/Products/Debug-iphonesimulator/Hikagemichi.app
xcrun simctl location $SIM set 35.6626,139.7414          # 会場（麻布台ヒルズ）
xcrun simctl launch   $SIM tech.gashin.hikagemichi
```

`.simdevice` は gitignored なので、他の人は自分の UDID を入れるか
`-destination "platform=iOS Simulator,name=iPhone 16"` に置き換える。

**ビルドは必ず `xcb` 経由**（この Mac では xcodebuild を全体で同時に1本に絞る包み。
`~/.gashin-helm/bin/xcodebuild` に symlink されていて、素の `xcodebuild` もここを通る）。
他の Mac では `xcb` をそのまま `xcodebuild` に読み替えてよい。

gashin-ws 側からは同じことを1行で回せる:

```bash
_tools/hikagemichi/hkm build     # xcodegen → xcb build
_tools/hikagemichi/hkm run       # install → 位置セット → launch
_tools/hikagemichi/hkm status    # API(Lambda・Regional)の生死
```

通しで触って各状態を撮るには UI テスト（`xcb ... test`）。
押す→送る→スライダー→出典 まで通る。画像は `.xcresult` の添付から出す。

## データの出どころは三段構え（崩さない）

| 段 | 相手 | いつ使うか | 入口 |
|---|---|---|---|
| 1 | チームの Regional API（EC2・mTLS） | 端末に**クライアント証明書がある時だけ** | `Sources/RegionalAPI.swift` / `RegionalPlanner.swift` |
| 2 | 自前の AWS Lambda Function URL | 証明書が無い・つながらない・3.5秒で返らない | `Sources/API.swift` |
| 3 | 同梱 `Resources/courses.json` | オフライン | `Sources/CourseRepository.swift` |

### なぜ三段にしたか

第一候補 `https://regional-api.test` は**私設CAの `.test` ホスト名**で、

1. クライアント証明書（Keychain の `kSecClassIdentity`）
2. 私設ルートCAの信頼
3. DNS 解決
4. 送信元IPの許可

の**4つが揃わないと一切つながらない**。会場でこの4つが揃う保証が無いので、
**壇上で死なないために**「証明書が入った瞬間に本番へ切り替わり、無ければ黙って第二候補へ落ちる」形にした。
第三段の同梱 JSON があるので、電波が無くてもデモは必ず最後まで動く。

`ATS は有効のまま`。証明書検証の無効化も `.test` 用の独自 TrustEvaluator も**書いていない**。
証明書と鍵は repo に入れない（Keychain のラベル `tech.gashin.hikagemichi.regional` から引く）。

Regional API で使っているのは4つだけ:
`GET /v1/routes/walking?...&profile=shade[&slot=]`（コースのスポット間を1脚ずつ・GeoJSON は**経度,緯度**の順）/
`GET /v1/snapshots` / `GET /v1/samples`（線の塗り分け・**1回16点・最大4回=64点まで**、ラスタ全体は落とさない）/
`GET /v1/places/search`。

## 影の計算

- 画面の影（グレー）は**手元の計算**。建物の底面を太陽の反対側へ `高さ ÷ tan(太陽高度)` だけ
  押し出し、凸包を取って `MKPolygon` にする（`ShadowEngine`）。太陽位置は NOAA の式（`SolarPosition`）。
  同梱の `buildings.json` は 188 棟なので、**あくまで即時のあたり**。
- ルートの**日向／日陰の塗り分けと日陰率は API 側**（PLATEAU LOD2 の実測高さ・約8万棟）が正。
  スライダーを動かすと手元の影がすぐ動き、0.45 秒後に API の実測で上書きされる。

## App Clip

`HikagemichiClip` ターゲット。インストールせずに、その場でコースを1本出すところまでを配る。

- bundle id は **親の bundle id + `.Clip`**＝`tech.gashin.hikagemichi.Clip`。
  **この規則から外れると Apple が受け付けない**（親が `tech.gashin.hikagemichi` なので `.Clip` を足すだけ）。
- `type: application.on-demand-install-capable`。親アプリに
  `dependencies: - target: HikagemichiClip / embed: true` を書くと `Hikagemichi.app/AppClips/` に埋め込まれる。
- **`NSLocationWhenInUseUsageDescription` は Clip 側の Info.plist にも要る。**
  親から継承されない。落とすと位置情報を触った瞬間に落ちる（`Info-Clip.plist`）。
- Clip の Info.plist には `NSAppClip` ディクショナリが要る。
  `NSAppClipRequestEphemeralUserNotification` は**入れていない**（通知を求めないので不要）。
- entitlements は Clip 側に `com.apple.developer.parent-application-identifiers`、
  親側に `com.apple.developer.associated-appclip-app-identifiers`。

### 15MB の上限

App Clip は**非圧縮で 15MB** を超えられない。なので:

- `Resources/` を丸ごとは入れない。**`courses.json` だけ**入れ、`buildings.json`（188棟・25KB）は入れない。
  `CourseRepository` は buildings が無ければ空配列で続くので、手元の影の描画だけが出ず、
  コースと API 由来の日陰率はそのまま動く。
- Sources は親と全部共有している（容量ではなく保守の都合）。

実測（2026-11-29・この repo の HEAD）:

| 成果物 | 構成 | 実測 |
|---|---|---|
| `HikagemichiClip.app`（Release） | バイナリ + courses.json | **2.0 MB**（2,096 KB）＝上限の 14% |
| `HikagemichiClip.app`（Debug） | 上 + `*.debug.dylib` | 1.9 MB |
| `Hikagemichi.app`（親・Debug、Clip 埋め込み込み） | | 3.7 MB |

```bash
xcb -project Hikagemichi.xcodeproj -scheme HikagemichiClip -sdk iphonesimulator \
    -configuration Release -destination "platform=iOS Simulator,id=$SIM" \
    -derivedDataPath build build
du -sh build/Build/Products/Release-iphonesimulator/HikagemichiClip.app
```

### App Clip Experience

`com.apple.developer.associated-domains` に `appclips:hikagemichi.gashin.tech` を書いてある。
**実機に配信しないと試せないので、設定はしてあるが検証していない。**
手元で確認したのは「起動用の URL を渡しても落ちないこと」だけ:

```bash
xcrun simctl install $SIM build/Build/Products/Debug-iphonesimulator/HikagemichiClip.app
xcrun simctl location $SIM set 35.6626,139.7414
xcrun simctl launch $SIM tech.gashin.hikagemichi.Clip \
  -_XCAppClipURL "https://hikagemichi.gashin.tech/walk?spot=azabudai"
```

→ 起動して地図・コースボタン・時刻スライダー・出典まで出て、位置情報の許可ダイアログが出る
（＝ Clip 側の `NSLocationWhenInUseUsageDescription` が効いている）。

## 罠（実際に踏んだものだけ）

### アプリ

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

### App Clip を足すときに踏んだもの（2026-11-29）

- **Clip の入口ファイルを `Sources/` に置くと親アプリが壊れる。** 親は `Sources` ディレクトリを
  丸ごと取り込むので、`@main` が `HikagemichiApp` と `HikagemichiClipApp` の2つになる。
  実際に出るのはこれ（確認済み）:

  ```
  Sources/HikagemichiApp.swift:3:1: error: 'main' attribute can only apply to one type in a module
  ClipSources/HikagemichiClipApp.swift:12:1: error: 'main' attribute can only apply to one type in a module
  ```

  なので入口は別ディレクトリ **`ClipSources/`** に置き（親はここを見ない）、Clip 側は
  `sources: - path: Sources / excludes: [HikagemichiApp.swift]` で親の入口だけ外す。
- **Clip の deploymentTarget を 16.0 にできない。** ソースを親と共有しているので、
  iOS 17 の API が通らない。`swiftc -target arm64-apple-ios16.0-simulator -typecheck` で出た実測:
  `onChange(of:initial:_:)`（ContentView 2箇所）/ `containerRelativeFrame` /
  `scrollTargetLayout` / `safeAreaPadding` / `scrollTargetBehavior` / `.viewAligned` /
  `scrollPosition(id:anchor:)`（SpotCardsView 6箇所）の **8件**。
  **Clip も 17.0** にしてある。16.0 で配りたければ、この8件を `if #available` で分岐させるか
  Clip 用に別の UI を書く必要がある。
- **Debug ビルドの `.app` のサイズで 15MB を見積もらない。** Debug は
  `HikagemichiClip.debug.dylib`（1.8MB）が別に入って、実体と構成が違う。
  **上限の判定は Release で測る。**

### repo を作るときに踏んだもの

- **`sips --resampleWidth 600` だけでは軽くならない。** 1206×2622 の地図スクリーンショットを
  600px に縮めても PNG のまま 877KB（ffmpeg の `-compression_level 100` でも 822KB）。
  地図は階調が多くてパレット化も効かない。**JPEG（`-q:v 4`）にして 135KB** に落とした。
  7枚で 13MB → 980KB。
- **`.gitignore` の `shots/` は `docs/shots` も巻き込む。** 先頭に `/` が無いパターンは
  **どの階層にも当たる**ので、原寸を外したつもりで縮小版まで無視された。`/shots/` と書く。
  `git check-ignore -v docs/shots/01-launch.jpg` で確かめる。
- **`git add` は1つでも当たらないパスがあると丸ごと失敗する。** 上の件で `docs/shots/*.jpg` が
  ignore に当たり、**同じコマンドで並べた他の14ファイルも1つも staged されなかった**
  （「ignored」の hint は出るが、残りが通ったようにも読める）。**`git add` の終了コードを必ず見る。**

## 出典・クレジット

アプリ内「ⓘ」→ 出典・クレジットに全部出している（運営の必須要件）。

- **LINKS:POWER of DATA x DATA 2026ハッカソンイベント**（国土交通省 Project LINKS）
- **© OpenStreetMap contributors**（ODbL 1.0）— 道路網・経路（Valhalla）
- **国土交通省 Project PLATEAU 東京23区 LOD2（加工済み）** — 建物の形状と高さ
- 写真は **Wikimedia Commons**（作者とライセンスを全件、カードと出典画面の両方に表示）

同梱データの1行:
`© OpenStreetMap contributors / PLATEAU 2022 東京23区 / LINKS:POWER of DATA x DATA 2026ハッカソンイベント`

## 既知の未解決

- **Regional API は未疎通。** クライアント証明書が無いので、**第二候補（Lambda）に落ちる経路しか
  通していない**。証明書が入れば第一候補へ自動で切り替わるが、その経路は実測していない。
- **手元の影は 188 棟のみ。** 同梱 `buildings.json` が麻布台まわり 188 棟なので、
  スライダーを動かしたときに出るグレーの影は会場周辺だけ。API 側（PLATEAU LOD2 約8万棟）が正。
- **ループのコースで始点と終点のピンが重なる。** 戻ってくるコースだと1番と最後のピンが
  同じ位置に描かれ、下のピンが押せない。
- **App Clip Experience の URL は未検証**（実機配信が要る）。
- App Clip は `buildings.json` を持たないので、Clip では**手元の影が描かれない**
  （コースと API 由来の日陰率は動く）。

## 開発メモ

ファイルごとの役割は [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md)。
