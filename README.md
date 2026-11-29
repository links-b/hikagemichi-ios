# ヒカゲミチ（iOS）

LINKS:POWER of DATA x DATA 2026ハッカソンイベントの提出物。AWS Regional API の歩行経路と日射データを使って、最短ルートと日陰ルートを比べる iPhone アプリです。

## 画面

| 画面 | AWS API から表示する内容 |
| --- | --- |
| 2点間 | 地点検索、最短と日陰の歩行経路、距離・所要時間・直達日射の比較 |
| 散歩コース | 現在地から約1.5 kmの周回経路、所要時間、見どころ |
| 3D | PLATEAU の USDZ と、公開スロットに対応する建物・地面のベイク済み照明 |
| 設定 | クライアント証明書の取り込み、接続先の設定、疎通確認、テレメトリの選択 |

歩行経路と散歩コースの結果は画面上部に表示します。散歩モードに切り替えると、現在地からの周回探索を開始します。探索中は進行状況を確認でき、途中でキャンセルしたり、失敗後に再試行したりできます。

2D の背景は OSM ベクタタイル、日射レイヤーは AWS のラスタです。「地図データ」で地面テクスチャの切り替えと取得状況の確認ができます。環境データは最新の公開スロットを使い、開発時は `-diag` を付けて「地図データ」で時刻を選べます。欠測、未公開、通信エラーは画面に反映します。

## 実行

前提は Xcode、XcodeGen、iOS 17 以降、Regional API 用のクライアント証明書（`.p12`）です。必要に応じて配布元のサーバー CA を iOS の証明書信頼設定で有効にしてください。

起動済みのシミュレータを使う例。

```bash
SIM='<UDID>'
xcodegen generate
xcodebuild -project Hikagemichi.xcodeproj -scheme Hikagemichi \
  -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath build build
xcrun simctl install "$SIM" build/Build/Products/Debug-iphonesimulator/Hikagemichi.app
xcrun simctl location "$SIM" set 35.6626,139.7414
xcrun simctl launch "$SIM" tech.gashin.hikagemichi
```

アプリの設定でクライアント証明書を取り込み、`GET /v1/snapshots` で接続を確認します。AirDrop やファイルアプリから `.p12` を開くと、設定のパスフレーズ入力に進めます。開発用 Mac に `xcb` がある場合は、ビルドコマンドの `xcodebuild` を `xcb` に置き換えられます。

## データの出典

- © OpenStreetMap contributors（ODbL 1.0）
- 国土交通省 PLATEAU 2022 東京23区（加工済み）
- Amazon Location Service Places
- LINKS:POWER of DATA x DATA 2026ハッカソンイベント（国土交通省 Project LINKS）

アプリ内の出典画面にも帰属表示があります。[AWS API 仕様](https://github.com/links-b/ec2-backend/blob/main/docs/api.md) · [開発メモ](docs/DEVELOPMENT.md)
