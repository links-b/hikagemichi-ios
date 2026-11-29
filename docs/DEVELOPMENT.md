# 開発メモ

## ビルド設定

`project.yml` を編集し、`xcodegen generate` で Xcode プロジェクトを生成します。生成した `.xcodeproj` は Git の管理外です。

| ターゲット | バンドル ID |
| --- | --- |
| Hikagemichi | `tech.gashin.hikagemichi` |
| HikagemichiUITests | `tech.gashin.hikagemichi.uitests` |

シミュレータの Debug ビルドは Keychain の entitlements を埋め込むため ad hoc 署名を使います。実機向けの署名と AppIcon は `project.yml` と `Info.plist` で管理します。クライアント証明書と秘密鍵は Git に登録しません。Regional API はアプリの Keychain に登録した識別情報を使います。

## AWS API と画面

| 用途 | エンドポイント |
| --- | --- |
| 地点の候補 | `/v1/places/search` |
| 経路比較 | `/v1/routes/walking` の `walking` と `shade` |
| 散歩コース | `POST/GET/DELETE /v1/routes/walking/explore/jobs` |
| 環境の公開時刻と表示 | `/v1/snapshots`、`/v1/samples`、`/v1/region` |
| 2D の背景地図 | `/v1/osm/tiles`、`/v1/osm/tile`、ベイク済み地面は `/v1/lighting/slots`、`/v1/lighting/tiles`、`/v1/lighting/texture` |
| 3D の形状 | `/v1/plateau/tiles`、`/v1/plateau/mesh` |
| 3D のベイク済み照明 | `/v1/lighting/slots`、`/v1/lighting/tiles`、`/v1/lighting/mesh`、`/v1/lighting/texture` |

iOS は Core Location の現在地、検索条件の入力、タイムゾーンと単位の表記、受信データの復号・座標変換・描画を担当します。経路・建物・日射の値は同じ契約の API 応答から表示します。環境経路とサンプルは選択した公開スロットに固定し、照明はカタログの atlas が USDZ と PNG の応答で一致した組だけを表示します。

2D・3D とも現在の表示範囲のアセットを並行取得し、揃ったタイルから表示します。アセット配信枠は AWS 側で管理されます。iOS はアセットの混雑応答に含まれる `Retry-After` に従い、表示範囲や接続設定が変われば不要になった取得を取り消します。

## 実装の入口

| ファイル | 役割 |
| --- | --- |
| `ContentView.swift` | モード、出発地と目的地、経路・散歩の結果、「地図データ」の操作と読み込み状態 |
| `RegionalAPI.swift`、`RegionalAssets.swift` | mTLS セッション、API リクエスト、応答型 |
| `RegionalEnrollment.swift`、`SettingsView.swift` | PKCS#12 の取り込み、接続先、疎通確認、任意のテレメトリ |
| `DestinationSearchView.swift`、`RouteCompare.swift` | 地点検索、経路と環境指標の比較表示 |
| `MapScreen.swift` | 2D の地図、経路、スポット、日射レイヤーの表示 |
| `Scene3DView.swift`、`Scene3DUSDZ.swift` | SceneKit、USDZ シーンとベイク済み照明の表示 |
| `Zstd.swift`、`vendor/zstd/` | AWS の `application/zstd` ラスタの展開 |

API の契約は [ec2-backend の API 仕様](https://github.com/links-b/ec2-backend/blob/main/docs/api.md)を参照してください。用途別の読み込みは表示範囲に絞り、HTTP の再試行は同じリクエストに対して行います。欠測を日向などの別の値で補わず、API の失敗はその機能の画面に表示します。

散歩モードに切り替えると、Core Location が取得した現在地から約1.5 kmの周回を探索するジョブを作成し、待機・探索の状態を画面上部に表示します。同じリクエスト ID での通信再試行は同じジョブに紐付きます。キャンセルや条件の変更時はポーリングを止め、サーバーへ取り消しを送ります。周回のジョブ API は対応バックエンドの配信が必要です。

2D の地面テクスチャと 3D のアセットは表示範囲から対象タイルを取り、画面の移動に合わせて更新します。2D の地面 PNG は最新公開スロットの atlas を確認して地図に重ねます。「地図データ」シートに地面テクスチャの切り替えと取得状況を表示し、`-diag` を付けた起動時は日射データの公開時刻も選べます。3D の照明を含むテクスチャは AWS のベイク済みデータです。
