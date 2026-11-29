# ヒカゲミチ（iOS アプリ）

LINKS:POWER of DATA x DATA 2026ハッカソンイベント（2026-11-29）の提出物。

**A→B を歩くとき、最短ルートと「日陰ルート」を並べて
「+2.9分で 日なた 67%減」と1行で出す iOS アプリ。** 会場は麻布台ヒルズ（35.6626, 139.7414）。
PLATEAU LOD2 の建物 79,998 棟の高さと太陽の位置から影を作り、
ルートを日なた／日陰で塗り分け、時刻スライダーを動かすと影が動く。

画面は2つ。上のセグメントで切り替える。

| | 何を見せるか |
|---|---|
| **2点間**（主役） | **行き先を名前で検索**（6,263件・オフライン）→ 現在地からの経路。**最短＝グレーの破線／日陰ルート＝太い線**を同時に引き、下に大きく「+2.9分で 日なた 67%減」。その下に「最短 13.0分 / 869m / 日陰45%」「日陰 13.4分 / 896m / 日陰55%」と、**どこで出した数字か**（チームAPI／端末のデータ） |
| **散歩コース** | 近くの実コース4本から、いまの時刻でいちばん日陰の多い1本を出す。**距離を決めて散歩を作る**（`/v1/routes/walking/explore`。返らなければ同梱コースに落ちる） |
| **設定**（歯車） | クライアント証明書（`.p12`）の取り込み・API のホスト名・つながるか試す・任意の送信（既定は切） |

数字は距離でなく**分**で見せる（徒歩 時速4km＝66.7m/分）。
「+191m」ではピンと来ないが「+2.9分」なら決められる、という本人の指示による。

<p>
  <img src="docs/shots/01-launch.jpg" width="200">
  <img src="docs/shots/02-course.jpg" width="200">
  <img src="docs/shots/03-card-swiped.jpg" width="200">
  <img src="docs/shots/04-evening.jpg" width="200">
</p>
<p>
  <img src="docs/shots/08-search.jpg" width="200">
  <img src="docs/shots/09-route.jpg" width="200">
  <img src="docs/shots/10-explore.jpg" width="200">
  <img src="docs/shots/11-settings.jpg" width="200">
</p>

上段＝起動／コース提案／カードを横スワイプ／夕方、
下段＝**行き先の検索／検索から引いた経路／散歩を作る／設定（証明書とホスト名）**。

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

## 2点間の比べ方（`RouteCompare`）

```
1. チームAPI: GET /v1/routes/walking?...&profile=walking        （slot は付けない）
             GET /v1/routes/walking?...&profile=shade&slot=…    （同じ slot）
             GET /v1/samples?points=lon,lat;…&slot=…            （1回16点・線の塗り分け）
2. 端末だけ: LocalRouter.compare(from:to:at:)                   （通信しない）
```

- **`slot` を付けるのは `profile=shade` と `/v1/samples` だけ。** `profile=walking` は時刻に
  依存しないので、付けると **400 `invalid_walking_profile`**。コード側でも弾いている。
- **比較は必ず同じ slot で。** `slot` は `/v1/snapshots` の先頭（最新）を使う。
- `selected_alternative` が false のことがある（すでに最短が日陰）。
  その時の見出しは「最短のままで日陰70%」。**壊れたように見せない。**
- 日没後は `daylight: false`。見出しは「いまは夜間です（日なたはありません）」。
- `selection_state` が `compared` 以外（`no_daylight` / `insufficient_data` /
  `no_comparable_alternative` / `sample_budget_exceeded`）の時は**割合を出さない**。
  理由の1行をそのまま出す。**0% と書かない。**
- **`null` は「不明」。** 日射・UV・風が取れていない点は 0 で埋めない。
- 端末だけの段の見出し（`+{分}分で 日なた {％}減`）は `route.py` の文字列そのまま。

## データの出どころは二段構え（崩さない）

| 段 | 相手 | いつ使うか | 入口 |
|---|---|---|---|
| 1 | チームの Regional API（ALB・mTLS） | 端末に**クライアント証明書がある時だけ** | `Sources/RegionalAPI.swift` / `RegionalAssets.swift` / `RegionalPlanner.swift` |
| 2 | **端末の中だけ**（同梱の歩行グラフ・PLATEAU・コース・地点・写真） | 証明書が無い・届かない・429/503 | `Sources/LocalRouter.swift` / `WalkGraph.swift` / `CourseRepository.swift` |

### なぜ二段にしたか

第一候補は**クライアント証明書（mTLS）が要る**ので、

1. クライアント証明書（Keychain の `kSecClassIdentity`）
2. ルートCAの信頼（**OS 側**の構成プロファイル）
3. DNS 解決
4. 送信元IPの許可
の**4つが揃わないと一切つながらない**。2026-11-29 12:26 に4つ揃って実際に 200 が返るようになったが、
会場で切れる可能性は残るので、**壇上で死なないために**
「証明書が入っていれば本番、落ちたら端末の中だけで出す」形にした。
端末の段は**一切通信しない**ので、電波が無くてもデモは最後まで動く。

`ATS は有効のまま`。証明書検証の無効化も独自の TrustEvaluator も**書いていない**。
ルートCAはアプリに同梱せず、OS の信頼設定（構成プロファイル）に入れる。
証明書と鍵は repo に入れない（Keychain のラベル `tech.gashin.hikagemichi.regional` から引く）。

Regional API 側は api.md の**全ルートに型で触れる**ようにしてある:
`/v1/grid`・`/v1/snapshots`・`/v1/snapshot`・`/v1/samples`（1〜16点）・`/v1/region`（zstd＋`X-Raster-*` を検算）・
`/v1/plateau/{tiles,mesh,buildings}`・`/v1/lighting/{slots,tiles,mesh,texture}`・`/v1/osm/{tiles,tile}`・
`/v1/places/search`・`/v1/routes/walking`（walking / shade / shade_wind）・`/v1/routes/walking/explore`・
`POST /v1/telemetry`（**既定では送らない**）。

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

> **2026-11-29 13:19 追記: 端末内の計算（A\* の経路探索・地点検索の索引・経路の日陰判定）は全部削除し、
> 経路と検索はチームAPI 1本にしました。** 削ったのは `LocalRouter.swift` / `WalkGraph.swift` /
> `PlaceIndex.swift` と同梱の `walkgraph.hkmg` / `places_local.json` と変換スクリプト2本。
> **オフラインでは、行き先の検索も2点間の経路も出せません**（取れない時は理由を出します）。
> 端末に残したのは**データだけ**＝散歩コース4本・写真11枚・PLATEAU の建物（地図の影と3D用）。
> 以下の節は自前 AWS を閉じた時点の記述で、端末内計算に関する部分はもう当てはまりません。

## いまの構えは二段（2026-11-29 12:30 に自前 AWS を全部閉じた）

バックエンドが二重になるのを避けるため、**自前の AWS（Lambda Function URL の
`/v1/courses`・`/v1/route` と、写真の S3）は全部やめた**。外に出る先はチームの
Regional API 1本だけで、それが使えない時は**端末の中だけ**で完結する。

| 段 | いつ使うか | 何で出すか |
|---|---|---|
| 1. **チームAPI**（mTLS） | 端末にクライアント証明書が入っている時 | `/v1/routes/walking` を `profile=walking` と `profile=shade` で**同じ slot** で2回。`/v1/places/search` で行き先、`/v1/samples`（1回16点）で線の塗り分け |
| 2. **端末のデータ** | 証明書が無い・会場の回線が死んだ・API が 429/503 | 同梱の歩行グラフ（OSM 33,311ノード/39,585エッジ）の **A\*** ＋ 同梱 PLATEAU 79,998棟の影。**どこへも通信しない** |

画面の隅に必ずどちらで出した数字かを出す（「チームAPI」／「端末のデータ」）。
第一候補が落ちた時は**黙って差し替えずに理由も出す**（例「チームAPIには届きませんでした（HTTP 429（request_budget_exhausted））」）。

### 端末だけの経路検索（`LocalRouter.swift`）

サーバ（`aws/lambda/route.py`）の計算をそのまま Swift に移した。**数式と係数は一字も変えていない**:

- 歩く速さ **66.7 m/分**（時速 4km）
- 日なたのエッジは `長さ × (1 + 1.6)`＝**日なた1mは日陰2.6m分**（発表資料の数字）
- 遠回りの上限は「出発地からの直線＋目的地への直線」が直線距離の **1.45倍**まで（下限 400m）
- 日陰かどうかは **20m ごと**に刻んで、中心線と**左右 5m** の3点（歩道の幅）
- 太陽高度 **0.5°** 以下は夜として比べない
- 見出しの文字列（`+{分}分で 日なた {％}減` / `同じ道です（すでに日陰が最短）`）も `route.py` のまま

日陰の判定は **`app.py` の `in_shade` と同じ光線の辿り方**（太陽の方向へ 5m ずつ 260m まで、
`距離 × tan(高度)` 以上の高さの建物の輪郭に当たったら日陰）。同じ PLATEAU 79,998 棟を見るので
サーバと同じ答えになる。

### データの作り方（同梱）

```bash
python3 tools/walkgraph_to_bin.py          # aws/lambda/walkgraph.json → Resources/walkgraph.hkmg（742KB）
python3 tools/build_places.py              # hikagemichi-data/azabudai/* → Resources/places_local.json（6,263件・716KB）
# 写真11枚は ~/links-hackathon/courses/photos/*.jpg を Resources/photos/ にコピー（5.2MB）
```

## 性能（実測・推測で直していない）

シミュレータ **Hikagemichi-Phone（iPhone 16 Pro Max・iOS 26）** / Debug ビルド。
実機はこれより速い。測り方は `-benchroute` `-benchsearch` `-benchslider` の起動引数。

| 何 | 実測 |
|---|---|
| 起動 → UI が出るまで | **457〜630ms**（プロセス開始からの実測） |
| 起動 → 地図に影が出るまで | **1,671ms**（PLATEAU 9,000棟を焼く 0.9〜1.0 秒を含む） |
| 同梱データの読み込み | courses.json 3ms / 歩行グラフ 13ms＋隣接 22ms＋格子 11ms / PLATEAU 79,998棟 17ms＋索引 134ms / 地点 6,263件 16ms＋2-gram索引 41ms |
| **検索（入力→候補）同梱** | min 0.06 / **中央 0.26** / max 4.97 ms（2-gram 索引）。索引を使わず全件走査すると min 2.15 / 中央 2.95 / max 5.59 ms |
| **検索（入力→候補）チームAPI** | 実測 約 300〜600ms（Amazon Location 経由） |
| **ルート検索 → 線が出るまで（端末だけ）** | min **323** / 中央 **612** / max **827** ms（影込み・4本）。**サーバ経由だった時は約 900ms** なので、端末の方が速い |
| ルート検索 → 線が出るまで（チームAPI） | **366〜699ms**（walking + shade の2本＋塗り分けのサンプル） |
| チームAPI の単発（実通信・`-probeapi`） | grid 129ms / snapshots 200ms / snapshot 56ms / samples 25ms / **region（zstd 64×64）60ms** / places 275ms / walking 30ms / **shade 274ms** / plateau tiles 104ms・buildings 270ms（2,170棟） / lighting slots 14ms・tiles 45ms / osm tiles 39ms・tile 19ms（MVT 311KB） / **explore 2.4〜5.5秒** |
| 時刻スライダー1段の影 | 中央 **0.95秒**（画面内 9,000棟・1400px に焼く）。コース4本の日陰率は 0.4ms |

**影の焼き方で2回やり直した。** 経路の日陰判定を「影を1枚の画像に焼いてから点を引く」で
作ったら、棟数を 30,000 に間引いても **1.8〜3.0 秒**かかり、しかも間引いた分サーバと答えが
変わった。`app.py` と同じ**点ごとの光線判定**に変えたら **0.3〜0.8 秒**になって、答えも揃った。

## 踏んだ罠（次に同じ所で溶かさないため）

### チームAPI（`ec2-backend/docs/api.md` 由来）

- **GeoJSON は 経度,緯度。** MapKit は `CLLocationCoordinate2D(latitude: p[1], longitude: p[0])`。
  入れ替えると座標が太平洋に飛ぶ。`/v1/samples` の `points` も `lon,lat` を `;` 区切り。
- **`profile=walking` に `slot` を付けると 400 `invalid_walking_profile`。** 呼ぶ側で弾いている。
- **環境プロファイル（shade / shade_wind）は直線 1.5km まで。** 超えると叩く前に落とす。
- **クエリに素の `+` が入るとサーバ側で空白になる。** `percentEncodedQuery` の `+` を `%2B` に直す。
- **`/v1/routes/walking/explore` は 2.4〜5.5 秒かかる。** クライアント側の 2.5 秒で切ると
  **成功するはずの応答を自分で止める**（実際に `The request timed out` を踏んだ）。
  環境プロファイルと explore だけ 10 秒にしてある。`URLSessionConfiguration` 側の上限が
  リクエスト単位の指定より優先されるので、そちらも伸ばす。
- **`mode=loop` は 422 のことも 200 のこともある**（12:40 は 422、14:15 は 1,222m で返った）。
  先方の回答は「同じ道を使わないループがあるか判断できないまま探索上限に達したら 422」。
  **422 なら片道で引き直す**（先方了解済み）。
- **型が合わない所は実通信でしか分からなかった。** `String?` で受けていて落ちたのは3つ:
  `source`（オブジェクト）・`axis_order`（配列 `["east","up","south"]`）・
  `color`（オブジェクト）。1箇所の型違いで**応答まるごと読めなくなる**ので、
  カタログの説明文は何が来ても落ちない型（`LooseValue`）で受けている。
- **`source` は文字列ではなくオブジェクト**（`{"name":"OpenStreetMap","extract":"Geofabrik Kantō",…}`）。
  `String?` で受けると `typeMismatch` で**応答まるごと読めなくなる**。2026-11-29 に実機で踏んだ。
- **metrics のキーは `mean_relative_uv_percent` と `mean_absolute_vertical_wind_mm_s`。**
  api.md の本文はキー名を書いていないので、短い名前で受けると**黙って nil**になる。両方見ている。
- **`mode=loop` の explore は 422 `route_search_limit` で返らない**（1200m・800m・seed を変えても同じ。
  向こうの探索予算）。loop を頼まれて 422 なら**片道で引き直す**。
- **欠測（null）は「不明」と出す。** `/v1/samples` は3層すべて null の点が普通に返る。**0 にしない。**
- **`204` は空タイル**（`/v1/osm/tile`）。エラーにしない。
- **ステータスと Content-Type を見てから復号する。** 生ラスタ（`application/zstd`）と JSON の
  エラー本文を取り違えない。`/v1/region` は `X-Raster-*` で長さを検算してから展開する。
- **429 / 503 は `Retry-After` を見てから指数バックオフ＋ジッタ**（最大3回）。
  UI テストで叩きすぎて **429 `request_budget_exhausted`** を実際に踏んだ。

### iOS 側

- **iOS の Compression / AppleArchive は zstd を扱えない**（LZFSE/LZ4/LZMA/ZLIB/Brotli/LZBITMAP だけ）。
  `/v1/region` を読むには復号器が要るので、facebook/zstd v1.5.6 の**単一ファイル復号器**を同梱した
  （`Sources/vendor/zstd/zstddeclib.c`・BSD-3）。**この生成物は GitHub の repo に置かれていない**
  （`raw.githubusercontent` から直に取ると 404）。tarball を落として
  `build/single_file_libs/create_single_file_decoder.sh` を走らせて作る。
- **シミュレータで Keychain に SecIdentity を入れると `-34018`（A required entitlement isn't present）。**
  Debug で署名を切っていると entitlements が埋まらないのが原因。`Hikagemichi.entitlements`
  （`keychain-access-groups`）を足し、**シミュレータでも ad-hoc 署名する**ようにして通した。
  署名を有効にすると、今度は UI テストの target が「Info.plist が無い」で落ちるので
  `GENERATE_INFOPLIST_FILE: YES` が要る。
- **証明書の有効期限は iOS からは読めない。** `SecCertificateCopyValues` も
  `kSecOIDX509V1ValidityNotAfter` も macOS 専用で、iOS SDK には無い（`cannot find … in scope`）。
  設定画面では subject と鍵の種類だけ出して、**期限は「通信時に分かる」と正直に書いている**。
- **iOS には curl の `--connect-to` に当たる仕組みが無い。** ホスト名を上書きできるようにしても、
  **DNS か サーバ証明書の SAN のどちらか**を先方に用意してもらわないと繋がらない
  （今回は ALB の実ホスト名で SAN が出たので解決した）。**ホストを変えても検証は緩めない。**
- **ルートCAはアプリに同梱しない。** OS の信頼設定（構成プロファイル／証明書信頼設定）側の仕事。
  独自の TrustEvaluator も ATS の例外も書いていない。シミュレータでの確認は
  `xcrun simctl keychain <UDID> add-root-cert root-ca.pem` で入れた。
- **繋がらない時は理由を3つに分ける**（識別情報が無い／サーバ証明書が信頼されていない／接続できない）。
  「繋がりません」の一言にしない（`RegionalAPI.classify`）。
- **検索の正規化は Python 側と一字一句そろえる。** `str.isalnum()` のような言語ごとに揺れる判定を
  使うと、長音符「ー」の扱いが Swift とズレて**検索が黙って 0 件**になる。残す字を直に並べてある
  （`tools/build_places.py` の `norm()` と `PlaceIndex.normalize`）。
- **`azabudai/*.json` のキーは `lng`。** `lon` で引くと**黙って None**（0 にもならない）。

## 既知の未解決

- **全ルートは実通信で1回ずつ叩いて確認済み**（`-probeapi`。上の表の数字がその実測）。
  `/v1/region` は zstd を端末で展開して値まで読めた（64×64・有効 2,123/4,096・平均 27 W/m²）。
- **3D タブ**は同梱の PLATEAU を先に表示し、証明書が登録されている場合は、
  表示範囲の USDZ タイル（overview）がすべて揃った時点でチームAPIの建物と地物に切り替える。
  通常は時刻に連動する SceneKit のライトで描画する。「ベイク済み照明」をオンにすると、
  最新公開スロットの建物・地面の USDZ と対応する PNG を取得し、atlas が一致したタイルから表示する。
- **`/v1/samples` は麻布台の2点で3層とも null が返った**（2026-11-29 12:30 / 14:15 とも）。
  画面には「不明」と出る。**0 で埋めない。**
- **テレメトリ（`POST /v1/telemetry`）は既定で送らない。** 設定で明示的に入れた時だけ。
- **端末だけの経路は麻布台まわり（歩行グラフの bbox 内）だけ。** 外に出ると
  「出発地か目的地が歩行者ネットワークの外です」と出る。
- **周回（loop）の散歩は向こうが返せないので片道に落ちる。**
- **手元の日陰率は画面に映っている区間だけで数える**（散歩コース側。影は画面＋20%しか作らない）。

## 開発メモ

ファイルごとの役割は [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md)。
