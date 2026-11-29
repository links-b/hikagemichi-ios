import Foundation
import SceneKit

/// 3D の建物を「どこから貰っているか」。画面にそのまま出す（発表で聞かれる）。
enum Scene3DSource: Equatable {
    /// 同梱の PLATEAU バイナリ（`buildings_plateau.hkmb`・79,998 棟）。**これが本線**
    case bundledPlateau(buildings: Int)
    /// チームの本番 API の GLB メッシュ（`/v1/plateau/mesh`）
    case remoteGLB(tile: String)

    var label: String {
        switch self {
        case .bundledPlateau(let n): return "端末の PLATEAU \(n)棟"
        case .remoteGLB(let tile):   return "チームAPI GLB \(tile)"
        }
    }
}

/// チームの本番 API が出す **PLATEAU の GLB メッシュ**と
/// **ベイク済み照明（KTX2）** の受け口。
///
/// `ec2-backend/docs/api.md` の「Building meshes」「Baked lighting textures」の節。
/// 仕様は読んである（軸は +X 東 / +Y 上 / +Z 南・メートル、置き場所は
/// カタログの `origin_world_m`、GLB は gzip で来るが URL 読み込みなら復号済みで
/// 先頭4バイトが `glTF`、KTX2 は ASTC 6×6 sRGB の Zstandard supercompression）。
///
/// **ただし 2026-11-29 の時点でクライアント証明書・ルートCA・DNS・送信元IP許可の
/// 4つが1つも揃っていないので、実通信は一度もできていない。**
/// なので 3D 画面は同梱の `.hkmb` で完結させ、ここは
/// 「来たら差し替えられる入口」として形だけ用意してある。
/// 実際に繋ぐときに足りないのは
///   1. mTLS の `URLSessionDelegate`（`_tools/hikagemichi` 側に CSR がある）
///   2. GLB → SceneKit の変換（SceneKit は glTF を直接読まない。下の `decode` 参照）
/// の2つだけで、座標の置き方はここに書いた通りで足りる。
enum Scene3DRemoteMesh {

    enum Failure: LocalizedError {
        case notConfigured(String)
        case notGLB
        case unsupportedFormat(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured(let m): return m
            case .notGLB:               return "GLB ではありません（先頭4バイトが glTF でない）"
            case .unsupportedFormat(let m): return m
            }
        }
    }

    /// カタログ（`/v1/plateau/tiles`）のタイル1枚ぶん。置き場所に要るものだけ。
    struct CatalogTile: Decodable {
        let id: String
        /// タイル北西角のローカル平面 [東, 南] メートル。GLB の頂点にこれを足す
        let origin_world_m: [Double]?
        let buildings: Int?
    }

    static func meshURL(tile: String, lod: String = "overview") -> URL? {
        // 2026-11-29 に自前 AWS を閉じたので、メッシュもチームの API から取る
        RegionalAPI.url(path: "/v1/plateau/mesh",
                        items: [URLQueryItem(name: "tile", value: tile),
                                URLQueryItem(name: "lod", value: lod)])
    }

    /// 1タイルの GLB を取ってノードにする。**いまは必ず失敗する**（上の理由）。
    /// 失敗の内容はそのまま画面に出して、同梱データに落ちる。
    static func fetchTile(_ tile: String, lod: String = "overview",
                          originWorldM: [Double]? = nil) async throws -> SCNNode {
        guard let url = meshURL(tile: tile, lod: lod) else {
            throw Failure.notConfigured("URL を組めませんでした")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        // Content-Encoding: gzip は URLSession が勝手に解く（復号後の先頭が glTF）
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw Failure.notConfigured(
                "GLB を取りに行けませんでした（\((resp as? HTTPURLResponse)?.statusCode ?? -1)）。"
                + "mTLS のクライアント証明書が未発行です")
        }
        return try decode(glb: data, originWorldM: originWorldM)
    }

    /// GLB のバイト列 → シーンのノード。
    ///
    /// **SceneKit は glTF/GLB を読めない**（`SCNSceneSource` が受けるのは
    /// scn / dae / abc / usd 系）。先頭4バイトだけ確かめて、変換が要ることを
    /// はっきり返す。ここに glTF → SCNGeometry を書けば差し替えは済む。
    static func decode(glb data: Data, originWorldM: [Double]?) throws -> SCNNode {
        guard data.count >= 12 else { throw Failure.notGLB }
        let magic = data.prefix(4)
        guard magic.elementsEqual([0x67, 0x6C, 0x54, 0x46]) else { throw Failure.notGLB }  // "glTF"
        let bytes = data.count
        throw Failure.unsupportedFormat(
            "GLB は受け取れました（\(bytes) バイト）が、SceneKit は glTF を直接読めません。"
            + "変換層を足すまでは同梱の PLATEAU で描きます")
    }

    /// GLB の頂点を置く位置。api.md のとおり x に `origin_world_m[0]`、
    /// z に `origin_world_m[1]` を足し、y はそのまま。
    static func placement(originWorldM: [Double]?) -> SCNVector3 {
        guard let o = originWorldM, o.count >= 2 else { return SCNVector3Zero }
        return SCNVector3(Float(o[0]), 0, Float(o[1]))
    }
}
