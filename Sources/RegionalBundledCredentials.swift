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
        guard let url = Bundle.main.url(forResource: "regional-client", withExtension: "p12"),
              let data = try? Data(contentsOf: url) else {
            Perf.log("同梱のクライアント証明書が見つかりません（開発ビルドでは入らないことがあります）")
            return
        }
        do {
            _ = try RegionalEnrollment.importP12(data: data, passphrase: passphrase)
            Perf.log("同梱のクライアント証明書を入れました")
        } catch {
            // 黙って失敗させない。ここで落ちると全 API が不通になり、画面上は
            // ただの通信エラーに見える。release 側（tf.py の verify_p12）でも
            // パスフレーズで開けるかを確かめているが、二重に出しておく。
            lastError = error.localizedDescription
            Perf.log("同梱のクライアント証明書を入れられません: \(error.localizedDescription)")
            assertionFailure("同梱の .p12 が開けない: \(error.localizedDescription)")
        }
    }

    /// サーバ信頼の判定。**同梱CAを起点に足したうえで、普通に検証する**。
    /// 通らなければ nil を返す（＝接続を切る。緩めない）。
    static func evaluate(_ trust: SecTrust, host: String) -> URLCredential? {
        if !anchors.isEmpty {
            SecTrustSetAnchorCertificates(trust, anchors as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)   // 公的CAでも通す
        }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        SecTrustSetPolicies(trust, policy)
        var err: CFError?
        guard SecTrustEvaluateWithError(trust, &err) else { return nil }
        return URLCredential(trust: trust)
    }
}
