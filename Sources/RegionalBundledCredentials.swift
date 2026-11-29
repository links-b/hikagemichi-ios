import Foundation
import Security

/// **誰の端末でも、何も入れずに使えるようにするための同梱分**。
///
/// チームAPI は「私設CAのサーバ証明書」＋「mTLS のクライアント証明書」で守られている。
/// 素のままだと端末ごとに
///   1. ルートCAを構成プロファイルで入れる
///   2. 設定 > 一般 > 情報 > 証明書信頼設定 で**手で** ON にする（Apple の仕様で自動化できない）
///   3. `.p12` をアプリに取り込む
/// の3手が要り、配った相手が誰も使えなかった。本人の判断（2026-11-29）で
/// **その3手をやめて、CA と識別情報をアプリに同梱する**ことにした。
///
/// ここで**検証を切ってはいない**。`SecTrustSetAnchorCertificates` で
/// 「このCAを信頼の起点に足す」だけで、鎖の検証もホスト名の照合もそのまま働く。
/// `SecTrustSetAnchorCertificatesOnly(false)` にしてあるので、公的CAに移っても
/// そのまま通る（先方に ACM 証明書への移行を issue #73 で依頼済み）。
///
/// 割り切った点: **同梱した秘密鍵は、アプリを配った相手には取り出せる**。
/// チーム内のデモ用の識別情報なので許容する。一般配布する時は必ず作り直す。
enum RegionalBundledCredentials {

    /// 同梱の取り込みが失敗した理由（設定画面に出す）。成功していれば nil。
    nonisolated(unsafe) private(set) static var lastError: String?

    /// 同梱の `.p12` のパスフレーズ。鍵と一緒に入っているので秘密ではない。
    ///
    /// 罠（2026-11-29）: ここを変えても `.p12` を作り直さないと意味が無い。
    /// 実際、先方からもらった `.p12`（パスフレーズ不明）をそのまま同梱していたため
    /// `SecPKCS12Import` が errSecPkcs12VerifyFailure で落ち、識別情報が1つも
    /// 入らず全エンドポイントが「証明書が無いので叩かない」になっていた。
    /// 作り直しは client.key / client.crt から:
    ///   openssl pkcs12 -export -out client-hkm.p12 -inkey client.key -in client.crt \
    ///     -certfile root-ca.pem -passout pass:hikagemichi \
    ///     -keypbe AES-256-CBC -certpbe AES-256-CBC -macalg sha256
    private static let passphrase = "hikagemichi"

    /// 同梱のルートCA（公開情報）。サーバ信頼の起点に足す。
    static let anchors: [SecCertificate] = {
        guard let url = Bundle.main.url(forResource: "regional-root-ca", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var out: [SecCertificate] = []
        var body = ""
        var inside = false
        for line in pem.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.contains("BEGIN CERTIFICATE") { inside = true; body = ""; continue }
            if line.contains("END CERTIFICATE") {
                inside = false
                if let der = Data(base64Encoded: body),
                   let c = SecCertificateCreateWithData(nil, der as CFData) { out.append(c) }
                continue
            }
            if inside { body += line.trimmingCharacters(in: .whitespaces) }
        }
        return out
    }()

    /// 起動時に1回、同梱の `.p12` を**毎回入れ直す**。
    ///
    /// 罠（2026-11-29 実機）: 「既に入っていれば上書きしない」にしていたら、
    /// 先方が証明書を再発行した後も端末に**古い識別情報が残り続け**、
    /// TLS で弾かれて地図も3Dも出なくなった。同梱の物は必ずビルド時点の最新なので、
    /// 起動のたびに入れ直すのが正しい。`-p12` で自分の物を指定した時だけそちらを残す。
    static func enrollIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        guard !args.contains("-p12") else { return }

        // ① 同梱の .p12（実機で開ける形＝PBE-SHA1-3DES で作った物）
        var p12Error: String?
        if let url = Bundle.main.url(forResource: "regional-client", withExtension: "p12"),
           let data = try? Data(contentsOf: url) {
            do {
                _ = try RegionalEnrollment.importP12(data: data, passphrase: passphrase)
                lastError = nil
                Perf.log("同梱のクライアント証明書を入れました（p12）")
                return
            } catch {
                p12Error = error.localizedDescription
                Perf.log("同梱の .p12 が実機で開けません: \(error.localizedDescription) → PEM 経路にうつります")
            }
        } else {
            p12Error = "同梱の .p12 が見つかりません"
        }

        // ② 鍵と証明書の PEM から直に組む。実機の SecPKCS12Import は対応が狭く、
        //    シミュレータで通った .p12 が実機だけで落ちることがある（2026-11-29 に実際に起きた）。
        if let c = Bundle.main.url(forResource: "regional-client-cert", withExtension: "pem"),
           let k = Bundle.main.url(forResource: "regional-client-key", withExtension: "pem"),
           let certPEM = try? String(contentsOf: c, encoding: .utf8),
           let keyPEM = try? String(contentsOf: k, encoding: .utf8) {
            do {
                _ = try RegionalEnrollment.importPEM(certPEM: certPEM, keyPEM: keyPEM)
                lastError = nil
                Perf.log("同梱のクライアント証明書を入れました（PEM 経路）")
                return
            } catch {
                lastError = "p12: \(p12Error ?? "-") / PEM: \(error.localizedDescription)"
                Perf.log("PEM 経路も失敗: \(error.localizedDescription)")
                return
            }
        }

        lastError = p12Error ?? "同梱の証明書が見つかりません"
        Perf.log("同梱のクライアント証明書を入れられません: \(lastError ?? "-")")
    }

    /// サーバ信頼の判定。**同梱CAを起点に足したうえで、普通に検証する**。
    /// 通らなければ nil を返す（＝接続を切る。緩めない）。
    static func evaluate(_ trust: SecTrust, host: String) -> URLCredential? {
        // **罠（2026-11-29 実測・これで半日溶かした）**
        // 渡された `SecTrust` に `SecTrustSetAnchorCertificates` で同梱CAを足して
        // `SecTrustEvaluateWithError` が true になっても、`.useCredential` で返した後に
        // **CFNetwork が自分でもう一度評価し直す**。その再評価にはこちらが足した
        // アンカーが効かないので `[root AnchorTrusted]` で落ち、接続は -9802 で切られる。
        // ログ上は「サーバ証明書OK」と出した 2ms 後に `TLS Trust result -9802` が並ぶ。
        //
        // だから2段にする:
        //   ① 鎖を取り出して**別の SecTrust** を作り、同梱CAを起点に普通に検証する
        //      （鎖もホスト名も確かめる。緩めていない）
        //   ② 本物だと分かったら、元の trust に `SecTrustSetExceptions` を貼る。
        //      例外は trust オブジェクトに残るので、CFNetwork の再評価でも通る。
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty else {
            Perf.log("サーバ証明書の鎖が取れません")
            return nil
        }
        var checkRef: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, policy, &checkRef) == errSecSuccess,
              let check = checkRef else {
            Perf.log("検証用の SecTrust を作れません")
            return nil
        }
        if !anchors.isEmpty {
            SecTrustSetAnchorCertificates(check, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(check, false)   // 公的CAでも通す
        }
        var err: CFError?
        guard SecTrustEvaluateWithError(check, &err) else {
            Perf.log("サーバ証明書の検証に失敗: host=\(host) anchors=\(anchors.count) err=\(err.map { String(describing: $0) } ?? "-")")
            return nil
        }

        // ここに来た時点で「同梱CAを起点にすれば正しい鎖・正しいホスト名」と確認済み。
        // 例外を作るには元の trust を一度評価しておく必要がある（失敗して構わない）。
        var ignored: CFError?
        _ = SecTrustEvaluateWithError(trust, &ignored)
        if let ex = SecTrustCopyExceptions(trust) {
            SecTrustSetExceptions(trust, ex)
        }
        // **例外を貼ったら、元の trust をもう一度評価して「通った状態」で返す。**
        // CFNetwork は credential の中の trust の**最後の評価結果**を見るので、
        // 失敗したままの trust を渡すとこちらの判断が無かったことになる。
        var again: CFError?
        let ok = SecTrustEvaluateWithError(trust, &again)
        Perf.log("例外を貼った後の再評価: \(ok ? "通った" : "まだ落ちる（\(again.map { String(describing: $0) } ?? "-")）")")
        return URLCredential(trust: trust)
    }
}
