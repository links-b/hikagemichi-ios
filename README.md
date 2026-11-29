# ヒカゲミチ（iOS アプリ）

LINKS:POWER of DATA x DATA 2026ハッカソンイベント（2026-11-29）の提出物。

**A→B を歩くとき、最短ルートと「日陰ルート」を並べて
「+2.9分で 日なた 67%減」と1行で出す iOS アプリ。** 会場は麻布台ヒルズ（35.6626, 139.7414）。
PLATEAU LOD2 の建物 79,998 棟の高さと太陽の位置から影を作り、
ルートを日なた／日陰で塗り分け、時刻スライダーを動かすと影が動く。

画面は2つ。上のセグメントで切り替える。

| | 何を見せるか |
|---|---|
| **2点間**（主役） | 現在地 → 行き先。**最短＝グレーの破線／日陰ルート＝太い線**を同時に引き、下に大きく `comparison.headline`（例「+2.9分で 日なた 67%減」）。その下に「最短 21.2分 / 日陰54%」「日陰 24.1分 / 日陰86%」 |
| **散歩コース** | 近くの実コース4本から、いまの時刻でいちばん日陰の多い1本を出す（最初に作った画面。残してある） |

数字は距離でなく**分**で見せる（徒歩 時速4km＝66.7m/分）。
「+191m」ではピンと来ないが「+2.9分」なら決められる、という本人の指示による。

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

**2点間（主役）**

1. 全画面の地図（MapKit・白ベース）。上のセグメントで「2点間 / 散歩コース」
2. 行き先を選ぶ（同梱コースのスポットから。フリーワード検索は作っていない）
3. 地図に**最短＝グレーの破線**と**日陰ルート＝太い線**を同時に引く。
   太い線は `shade_points` の `shade` で日陰＝濃い青／日なた＝薄い青に塗り分ける
4. 下に大きく `comparison.headline`（例「**+2.9分で 日なた 67%減**」）。
   **弱視なのでこの1行だけ特に大きく・高コントラスト**（全体を拡大UIにはしない）
5. その下に「最短 21.2分 / 日陰54%」「日陰 26.0分 / 日陰83%」の2行
6. 時刻スライダーを動かすと**建物の影が動き**、指を離すとその時刻で経路を引き直す

**散歩コース**（最初に作った画面・残してある）

1. 下に「散歩コースを提案」。押すと近くのコースが1本選ばれ、青い線で引かれる
2. スポットにピン、カードを横スワイプ（写真・名前・説明・そこまでの距離と分）
3. 上部にコースの合計（距離・所要・**その時刻の日陰率**）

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

## 2点間 API（`/v1/route`）

```
GET {API_BASE}/v1/route?from=LAT,LON&to=LAT,LON&at=ISO8601
```

- `at` の `+` は**必ず `%2B` にする**（素の `+` は空白に化けて 400）。`API.jst` で作って置換している。
- 応答は約 0.7〜2.0 秒（実測 730ms / 2011ms）。`RouteAPI.timeout = 8` 秒。
- `comparison.same_route` が true のことがある（すでに最短が日陰）。
  その時 `headline` は「同じ道です（すでに日陰が最短）」。**壊れたように見せない。**
- 日没後は `daylight: false` で `shady` / `comparison` が null。見出しは「いまは夜間です」。
- 400 のときは `{"error": "..."}` が日本語で返るので、そのまま画面に出す。
- **見出しの文字列はサーバが作った物をそのまま出す**（アプリ側で言い換えない）。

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

## 影の計算（2026-11-29 に作り直した）

**画面に描くグレーの影も、日陰率も、PLATEAU LOD2 の 79,998 棟から出している。**
以前は画面が OSM 由来 188 棟・API が PLATEAU 8万棟で、**見えている影と数字が別物**だった。

- 建物の底面を太陽の反対側へ `高さ ÷ tan(太陽高度)` だけ押し出し、凸包を取る（`ShadowEngine`）。
  太陽位置は NOAA の式（`SolarPosition`）。影の長さは 1200m で切る（日の出直後の無限長を止める）。
- **空間索引**（`BuildingStore`）。約 100m 四方のセルに建物を入れ、画面に映っている範囲のセルだけ引く。
  AWS Lambda 側 `app.py` の GRID と同じ考え方だが、iOS では**自分の影が画面に届く建物だけ**に絞る
  （「いちばん高い 333m の建物の影の長さ 523m ぶん広げて引く」をやると、
  その巻き添えで 8m の建物まで数万棟拾ってしまう）。
- **影は 1 枚の白黒画像に焼いて、1 個の overlay で塗る**。経緯は下の「描画をどう直したか」。

### 建物データはバイナリで同梱（JSON ではない）

`tools/plateau_to_bin.py` で `buildings_plateau.json`（16,439,556 バイト）を
`Resources/buildings_plateau.hkmb`（5,689,436 バイト）へ変換して同梱している。

```bash
python3 tools/plateau_to_bin.py \
    ~/links-hackathon/aws/lambda/buildings_plateau.json \
    Resources/buildings_plateau.hkmb
```

**選んだのは (a) バイナリ変換。** 理由は実測で 2 桁違ったから（iPhone 16 シミュレータ）:

| | 16MB JSON を `JSONDecoder` | `.hkmb` を memcpy |
|---|---|---|
| 79,998 棟の読み込み | **461.5 / 465.6ms** | **10.1〜20.6ms** |

書式は固定長（magic / version / 棟数 / 頂点数 / bbox / 高さ float32 / 輪郭の先頭 index uint32 /
1棟の bbox float32×4 / 頂点 int32×2）。緯度経度は **1e6 倍の int32**（micro degree）で持つ。
float32 だと経度 139.7 の分解能が約 1.1m しか無く輪郭がよれる。

**repo に入れるのは `.hkmb` だけで、元の 16MB JSON は入れない。**
変換スクリプトと入力の場所を README に書いてあれば作り直せるし、
同じデータを 2 つの形で持つと片方だけ古くなる。
（`tf.py release` はコミット済み HEAD をビルドするので、`.hkmb` が untracked だと
 **実機だけ影が出ない**。必ず commit すること。）

### 描画をどう直したか（3回やり直した）

8万棟を描く方法を3つ試して、実測で選んだ。すべて iPhone 16 シミュレータ・Release。

| やり方 | 影の計算 | 地図への反映 | 1タイルの描画 |
|---|---|---|---|
| ① 棟ごとに `MKPolygon` を overlay（元のやり方） | 790ms | **115 秒経っても終わらない**（実質フリーズ） | － |
| ② 全部を 1 枚の `CGPath` にして `MKOverlayRenderer` で塗る | 4.6ms | 0.2ms | **778〜2238ms** |
| ③ **自前で白黒に焼いて 1 枚の画像として塗る**（採用） | **9.4ms** | **0.2〜0.5ms** | **1.1〜2.6ms** |

- ① は `MKPolygonRenderer` が棟の数だけ作られる。188 棟でも overlay の入れ替えに 25ms かかる。
- ② は overlay が 1 個になるので入れ替えは速いが、**タイルを描くたびに 9,000 サブパスの
  エッジ表を CoreGraphics が作り直す**。地図は 1 画面でも数タイルあるので、指が止まる。
- ③ は `ShadeMask`。1 棟ずつ自分の凸多角形だけを走査線で塗る（触るのは数十ピクセル）。
  解像度は画面の幅を 1400px で割った値（＝だいたい実機のピクセル）なので、
  引いても寄ってもブロックに見えない。重なった影が二重に濃くならないのも自然に効く。
- 日陰率も同じ白黒を見るだけ。`CGPath.contains` を点ごとに呼ぶと**コース1本で 104ms**、
  4本比べる「コース提案」で 0.42 秒かかっていたのが **0.1ms 以下**になった。

### 実測（変更前 → 変更後）

iPhone 16 シミュレータ。「変更前」は 2026-11-29 朝の HEAD（`6967b5a`）に
PLATEAU を素の JSON で読ませたもの。**Debug と Release で 1 桁違うので構成を揃えて並べている。**

| 測ったもの | 変更前 188棟(Debug) | 変更前 PLATEAU 素JSON(Debug) | 変更後(Debug) | **変更後(Release)** |
|---|---|---|---|---|
| (1) 起動 → 地図に影が出るまで | 392ms | 1,726〜2,234ms | 10,089ms※ | **388〜643ms** |
| (2) コース提案（4本の日陰率） | 9.7ms | 3,764ms | － | **0.1ms** |
| (3) 時刻スライダー1段の影計算（中央値） | 0.9ms | 790ms | 124.9ms | **9.4ms**（最大 16.8ms） |
| 　同・日陰率 | 1.7ms | 992ms | 113.2ms | **0.0ms** |
| 影を地図に反映（main スレッド） | 25.0ms / 188 overlay | **>115,000ms**（終わらない） | 0.3ms / 1 | **0.2〜0.5ms / 1** |
| 1タイルの描画 | － | － | － | **1.1〜2.6ms** |
| 建物データの読み込み | 1.6ms（25KB JSON） | 461.5ms（16MB JSON） | 16.6ms＋索引105.7ms | **12.3ms＋索引1.4ms** |

※ Debug の (1) が 10 秒なのは、同じ起動でスライダー57段のベンチを回しているため。
ベンチ無しの Debug 単体は測っていない。Release の 388ms が素の値。

**影の計算は main スレッドではなく `ShadowModel` の専用列で回る**ので、
9.4ms でも指は止まらない（走るのは常に1本、待ちは最後の1件だけ残して途中は捨てる）。
計測は `CFAbsoluteTimeGetCurrent()` ＋ `os_log`。再現:

```bash
xcrun simctl launch booted tech.gashin.hikagemichi -benchslider -autocourse
xcrun simctl spawn booted log stream --level info --predicate 'process == "Hikagemichi"' --style compact | grep perf
```

## App Clip（作ったが外した・2026-11-29）

**配布は TestFlight になったので、App Clip ターゲットは repo から外した。**
`HikagemichiClip` / `ClipSources/` / `Info-Clip.plist` / `HikagemichiClip.entitlements` と、
親の `dependencies`（embed）を削除している。

外した理由は容量ではなく**配信で弾かれるから**:

- 署名や設定の揃っていない埋め込みバンドルがあると `ITMS-90379`（CFBundleVersion 不一致）になる。
- 配信ツール `tf.py` の `validate_ipa()` は**埋め込みの `.app` すべてにアイコンを要求**し、
  `patch_all_bundle_versions()` は `endswith("Info.plist")` でファイルを探すので
  **`Info-Clip.plist` を拾えない**。つまり自動の手当てが効かない。

以下は**記録**（一度作って動かしたので、戻すときのために残す）。
実測では Release の Clip は **2.0MB＝上限 15MB の 14%** で通っていた。

<details>
<summary>当時の作り（クリックで開く）</summary>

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

</details>

## TestFlight に出すための設定

- `DEVELOPMENT_TEAM: QKL495VRXU` / `CODE_SIGN_STYLE: Automatic` /
  `CODE_SIGNING_REQUIRED: "YES"` / `CODE_SIGNING_ALLOWED: "YES"` を **base** に置く。
  シミュレータ用の `NO` は `configs.Debug` にだけ残す。
  **base に `NO` を置いたままだと archive は無署名で通って export で落ちる。**
- `Info.plist` に **`UIRequiresFullScreen: true`**。`tf.py` の `validate_ipa()` は
  device family を見ずに「iPad 4方向の `UISupportedInterfaceOrientations~ipad`」か
  `UIRequiresFullScreen` のどちらかを必ず要求するので、`TARGETED_DEVICE_FAMILY: "1"`
  （iPhone のみ）でも引っかかる（Apple 側は ITMS-90474）。
- アイコンは `Resources/Assets.xcassets/AppIcon.appiconset/`（1024×1024・**RGB / α無し**）。
  `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` と、手書き plist なので保険で
  `CFBundleIconName: AppIcon` も入れている。1枚も無いと ITMS-90022/90023/90391/90713、
  α付きだと ITMS-90717 で弾かれる。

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

### 8万棟を描くときに踏んだもの（2026-11-29）

- **`MKPolygon` を棟の数だけ足すと、地図が入れ替わらないまま戻ってこない。**
  79,998 個の overlay を `addOverlays` した後、**115 秒待っても**次の行に進まなかった
  （クラッシュもせず、ただ固まる）。188 棟でも 25ms かかる。
- **1 枚の `CGPath` にまとめても、描画は速くならない。** overlay の入れ替えは 0.2ms になるが、
  `MKOverlayRenderer.draw` が**タイルごとに**呼ばれ、9,000 サブパスのエッジ表を
  そのたびに作り直すので 1 タイル 0.8〜2.2 秒。**「overlay を減らした」で安心しない。**
- **`CGContext.fillPath` でまとめて焼くのも同じ理由で遅い。** 1 回の塗りに見えるが
  中身はエッジ表。1 棟ずつ自分の多角形だけ走査線で塗る方が 2 桁速い。
- **`CGPath.contains` は点ごとに全サブパスを見る。** コース1本（約 220 点）で 104ms。
- **`MKMapPoint(coordinate)` は 1 点ごとに log/tan を踏む。** 47万頂点だと効く。
  この bbox（約 2.9km）の中なら緯度→y の 1 次近似で足り、**誤差は実測 0.12m**。
- **幅 0 の `MKMapRect` を `union` しても広がらない**（片方が empty 扱いで消える）。
  点の集まりから矩形を作るときは min/max を自分で取る。
  これで経路のフィットが 1 点に潰れ、地図が明後日の場所を映していた。
- **2つの画面で同じ `MKPolyline` のサブクラスを使うと、片方の掃除がもう片方を消す。**
  `removeOverlays(filter { $0 is RoutePolyline })` で 2点間の日陰ルートが消えた。
  `isPair` の印で分けている。
- **レイアウト前の `MKMapView.visibleMapRect` はあてにならない。**
  幅が付く前の値で影の範囲を決めると、データの bbox と重ならず **0 棟**になって影が消える。
  `bounds.width > 50` を見てから使う。
- **`URLSession.shared.configuration` は読み取り専用の複製。** そこに `urlCache` を差しても
  何も起きない（コンパイルも通らない）。写真は自前セッション（`ImageLoader`）で取る。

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

## 既知の未解決（更新版）

- **Regional API は未疎通。** クライアント証明書が無いので、**第二候補（Lambda）に落ちる経路しか
  通していない**。証明書が入れば第一候補へ自動で切り替わるが、その経路は実測していない。
- **手元の日陰率は「画面に映っている区間」だけで数える。** 影は画面＋20% の範囲しか作らないので、
  コースの一部が画面外だとその区間は分母に入れない（日向と数えると嘘になるため）。
  コースを選ぶと地図が全体に合うので普段は問題にならないが、**手で大きく寄せると数字が変わる**。
  API の `shade_ratio_now` があるときはそちらを優先する。
- **行き先はピッカーのみ。** 同梱コースのスポット（東京タワー・増上寺・愛宕神社・虎ノ門ヒルズ・
  六本木ヒルズ・毛利庭園・麻布十番・善福寺など）から選ぶ。フリーワード検索は今回作らない。
- **周回（家のまわりを20分）は今回やらない。** 地下経路・車椅子の段差アイコンも今回はやらない。
- **スクリーンショットの自動撮影でシミュレータの位置情報ダイアログが残ることがある。**
  `showsUserLocation = true` は MapKit 自身が許可を求めるので、`-autocourse` のときは
  現在地の青丸を出さないようにした。それでも一度出たダイアログが居座ることがあり、
  **シミュレータを再起動しても消えない**ケースを踏んだ（アプリ側の不具合ではない）。
- **ルートの線に沿った影の「読み」は、時刻スライダーを動かすと API を1回叩く。**
  WAF が 60秒・同一IPあたり約100リクエストで効くので、ドラッグ中は投げていない。

## 開発メモ

ファイルごとの役割は [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md)。
