# 開発メモ（どこを触ればいいか）

チームの他の人が触れるように、ファイルごとの役割を1行ずつ。
使い方・罠は [`../README.md`](../README.md)。

## 最初の1回

```bash
brew install xcodegen
xcodegen generate     # project.yml → Hikagemichi.xcodeproj（生成物なので commit しない）
open Hikagemichi.xcodeproj
```

`.xcodeproj` は gitignored。**Xcode でターゲットやファイルを足しても、`project.yml` に
書かないと次の `xcodegen generate` で消える。** 構成の正典は `project.yml` ひとつ。

## ターゲットは2つ

| ターゲット | 何 | bundle id |
|---|---|---|
| `Hikagemichi` | 本体アプリ | `tech.gashin.hikagemichi` |
| `HikagemichiUITests` | 通しで触って各画面を撮る UI テスト | `tech.gashin.hikagemichi.uitests` |

**Debug でも ad-hoc 署名している**（`CODE_SIGN_IDENTITY[sdk=iphonesimulator*] = "-"`）。
署名を切ると `Hikagemichi.entitlements` が埋まらず、**Keychain に証明書を入れる所で
`-34018`** になる。テスト側は `GENERATE_INFOPLIST_FILE: YES` が要る（署名に Info.plist が要るため）。

**Clip は Sources を親と丸ごと共有している**（`HikagemichiApp.swift` だけ除外）。
つまり `Sources/` に足したファイルは**両方に入る**。Clip に入れたくない物は
`project.yml` の Clip 側 `excludes` に書く。リソースは共有していない
（Clip には `Resources/courses.json` だけ。15MB の上限があるため）。

> **2026-11-29 13:19: 端末内の計算を削除し、経路と検索は API 一本化。**
> `LocalRouter.swift` / `WalkGraph.swift` / `PlaceIndex.swift` と
> `Resources/walkgraph.hkmg` / `Resources/places_local.json` は削除済み。
> `PlaceHit` は `Sources/PlaceHit.swift` に移した。

## Sources/（UI）

| ファイル | 役割 |
|---|---|
| `HikagemichiApp.swift` | **親アプリの入口**。`@main`。UI は `ContentView` 1つの Scene に閉じてある。**触ると Clip も巻き添えになるので触らない** |
| `ContentView.swift` | 画面全部の司令塔。現在地・行き先・時刻スライダー・影の再計算・経路の呼び出しの順番をここで握る。一番大きい |
| `DestinationSearchView.swift` | **行き先を名前で探す画面**。チームAPI（`/v1/places/search`）→ 同梱データの順。入力は 200ms 置いてから1回だけ投げる |
| `SettingsView.swift` | **クライアント証明書（.p12）の取り込み**・API ホスト名の上書き・`GET /v1/snapshots` で疎通確認・テレメトリの可否 |
| `MapScreen.swift` | `MKMapView` の `UIViewRepresentable` 包み。ピン・ルートの線（日向／日陰の塗り分け）・影のポリゴン・画角合わせ。POI 消しもここ |
| `SpotCardsView.swift` | 下の横スワイプのカード。写真・名前・説明・そこまでの距離と分 |
| `CreditsView.swift` | 「ⓘ」→ 出典・クレジット（運営の必須要件）。写真ごとの作者とライセンスも全件ここ |
| `PlaceIndex.swift` | 同梱 6,263 件の地点検索。読み込み時に 2-gram の転置索引を作る。**正規化は `tools/build_places.py` の `norm()` と一字一句同じ**にする（片方だけ直すと黙って0件） |
| `WalkGraph.swift` | 同梱の歩行グラフ（`walkgraph.hkmg`）。CSR の隣接と 0.001度の格子索引 |
| `LocalRouter.swift` | **端末だけの経路検索**。`aws/lambda/route.py` の A\* と係数をそのまま移植。日陰判定は `app.py` の `in_shade` と同じ光線の辿り方 |
| `RouteCompare.swift` | 二段構えの入口（チームAPI → 端末）。`RouteComparison` が画面に渡る唯一の形。explore もここ |
| `RegionalAPI.swift` | チームAPI の中核（mTLS セッション・ホスト名・リトライ・snapshots/samples/region/places/routes） |
| `RegionalAssets.swift` | チームAPI の残り（PLATEAU・焼いた光・OSM タイル・テレメトリ） |
| `RegionalEnrollment.swift` | `.p12` を読んで Keychain に入れる（`SecPKCS12Import` → `SecItemAdd`）。`-p12 <パス> -p12pass <…>` の裏口つき |
| `Zstd.swift` + `vendor/zstd/` | `/v1/region` の `application/zstd` を展開する（iOS の Compression は zstd を扱えない） |
| `Theme.swift` | 色の定義。**彩度のある色はルート・現在地・選択中スポットの3つだけ**。増やさない |

## Sources/（データ）

| ファイル | 役割 |
|---|---|
| `Models.swift` | `Course` / `Spot` / `Building` / API のレスポンス型。JSON のスキーマを変えるならまずここ |
| `CourseRepository.swift` | 同梱のコース JSON と建物データを読む |
| `API.swift` | 静的なスポット写真の S3 URL |
| `RegionalAPI.swift` | mTLS セッション。Keychain からクライアント識別情報を取得して TLS に提示する |
| `RouteAPI.swift` | Regional API の最短と日射プロファイルを比較画面用に変換する |
| `RegionalPlanner.swift` | Regional API を「コースの脚ごとに歩行経路を引く」形で使う層。1回押すごとの通信を10本以内に抑える |
| `LocationProvider.swift` | 現在地。取れないときは会場（麻布台ヒルズ 35.6626, 139.7414）に落ちる |

## Sources/（計算）

| ファイル | 役割 |
|---|---|
| `SolarPosition.swift` | 太陽の高度と方位（NOAA Solar Calculator と同じ式）。ネットワーク不要・純関数 |
| `ShadowEngine.swift` | 建物の底面を太陽の反対側へ `高さ ÷ tan(高度)` 押し出して凸包→`MKPolygon`。太陽が低すぎたら空を返す |
| `RouteMath.swift` | 線に沿った距離・最近傍の点など、地図まわりの小さい計算 |

## ClipSources/

| ファイル | 役割 |
|---|---|
| `HikagemichiClipApp.swift` | **App Clip の入口**。`@main`。`ContentView` をそのまま出し、起動 URL（`NSUserActivityTypeBrowsingWeb`）を受ける。**`Sources/` に置かないこと**（親が拾って `@main` が2つになる） |

## Resources/

| ファイル | 中身 |
|---|---|
| `courses.json` | 実コース4本（麻布台・虎ノ門・麻布十番）、スポット計19、写真クレジット11件、出典の1行。**Clip にも入る** |
| `buildings.json` | 会場周辺 188 棟の底面と高さ。手元の影の描画用。**Clip には入れていない** |
| `Photos/` | 空（写真は S3 から取る。`API.photoBase`） |

## 設定ファイル

| ファイル | 役割 |
|---|---|
| `project.yml` | **構成の正典**。ターゲット・スキーム・ビルド設定。ここを直して `xcodegen generate` |
| `Info.plist` | 親アプリ。位置情報の説明・縦固定・ライトモード固定 |
| `Info-Clip.plist` | Clip。**`NSAppClip` 辞書と `NSLocationWhenInUseUsageDescription` が要る**（親から継承されない） |
| `Hikagemichi.entitlements` | 親。`associated-appclip-app-identifiers` |
| `HikagemichiClip.entitlements` | Clip。`parent-application-identifiers` と `appclips:` の associated domain |
| `.simdevice` | 専用シミュレータの UDID。**機材固有なので gitignored**。自分の UDID を入れる |

## UITests/

`DemoFlowUITests.swift` — 押す→送る→スライダー→出典 まで通して、各状態を screenshot で `.xcresult` に残す。
README に貼る画像はここから出している。

## 触るときの決まり

- **ビルドは `xcb` 経由**（この Mac では xcodebuild を全体で1本に絞っている）。他の Mac では `xcodebuild` に読み替え。
- **`git add -A` を使わない。** 証明書・鍵・`.secrets/`・`build/` を巻き込む。個別パスだけ add。
- **証明書と鍵は repo に入れない。** Regional API の identity は Keychain
  （ラベル `tech.gashin.hikagemichi.regional`）から引く。
- **スクリーンショットは `docs/shots/` に 600px の JPEG で置く。** 原寸の `shots/` は gitignored
  （1枚2MBで repo が太る）。
- 経路・観測データの通信は Regional API の mTLS に統一する。接続できなければ同梱コースを使用する。
- **「日陰」と言い切らない。** 原意は「直達日射が少ない」。画面の文言を変えるときも守る。
