import Foundation
import Security

/// クライアント証明書（`.p12`）を端末に取り込む経路。
///
/// `RegionalAPI.identity()` は Keychain のラベル `tech.gashin.hikagemichi.regional` を
/// 引くだけなので、**そこに入れる手段**がこのファイル。
/// 取り込みが終わると AWS Regional API にクライアント証明書を提示できる。
///
/// ルートCAは**この中で足さない**。OS の信頼設定（構成プロファイル or
/// 設定 > 一般 > 情報 > 証明書信頼設定）側の仕事で、アプリ側で信頼を足したり
/// 検証を緩めたりはしない。
enum RegionalEnrollment {

    enum Failure: Error, LocalizedError {
        case cannotRead(String)
        case wrongPassphrase
        case noIdentity
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .cannotRead(let m):  return "ファイルを読めません（\(m)）"
            case .wrongPassphrase:    return "パスフレーズが違います"
            case .noIdentity:         return "この .p12 に鍵と証明書の組が入っていません"
            case .keychain(let s):
                let m = SecCopyErrorMessageString(s, nil) as String? ?? "\(s)"
                return "Keychain に入れられません（\(m)）"
            }
        }
    }

    /// いま入っている識別情報の説明（画面に出す用）。入っていなければ nil。
    ///
    /// 罠: **有効期限は iOS からは読めない**。`SecCertificateCopyValues` も
    /// `kSecOIDX509V1ValidityNotAfter` も macOS 専用で、iOS SDK には無い
    /// （`cannot find ... in scope` でビルドが落ちる）。DER を自分で解くほどの
    /// 価値は無いので、ここでは subject と鍵の種類だけ出す。
    struct Summary {
        let subject: String
        /// 公開鍵のビット数など（取れた時だけ）
        let keyNote: String?

        var expiryText: String {
            (keyNote.map { $0 + "・" } ?? "") + "有効期限は iOS からは読めません（期限切れは通信時に分かります）"
        }
    }

    static func summary() -> Summary? {
        guard let id = RegionalAPI.identity() else { return nil }
        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(id, &certRef) == errSecSuccess, let cert = certRef else { return nil }
        let subject = (SecCertificateCopySubjectSummary(cert) as String?) ?? "（名前が読めません）"
        var keyNote: String? = nil
        if let key = SecCertificateCopyKey(cert),
           let attrs = SecKeyCopyAttributes(key) as? [String: Any] {
            let bits = attrs[kSecAttrKeySizeInBits as String] as? Int
            let type = (attrs[kSecAttrKeyType as String] as? String) == (kSecAttrKeyTypeRSA as String) ? "RSA" : "EC"
            keyNote = bits.map { "\(type) \($0)bit" } ?? type
        }
        return Summary(subject: subject, keyNote: keyNote)
    }

    /// `.p12` を読んで Keychain に入れる。同じラベルの物は先に消す（入れ替え）。
    @discardableResult
    static func importP12(at url: URL, passphrase: String) throws -> Summary? {
        // Files アプリ由来の URL は読む前に調整が要る（security-scoped）
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw Failure.cannotRead(error.localizedDescription) }
        return try importP12(data: data, passphrase: passphrase)
    }

    @discardableResult
    static func importP12(data: Data, passphrase: String) throws -> Summary? {
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: passphrase]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        // -25264 = errSecPkcs12VerifyFailure（iOS の SDK では名前で引けないことがあるので数値で持つ）
        if status == errSecAuthFailed || status == OSStatus(-25264) { throw Failure.wrongPassphrase }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let array = items as? [[String: Any]],
              let identity = array.first?[kSecImportItemIdentity as String] else {
            throw Failure.noIdentity
        }

        // 入れ替えなので、同じラベルの物は先に消す
        remove()

        // `kSecValueRef` に identity を渡すと class は推測される（kSecClass は付けない）。
        let add: [String: Any] = [
            kSecValueRef as String: identity,
            kSecAttrLabel as String: RegionalAPI.identityLabel,
        ]
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            throw Failure.keychain(addStatus)
        }
        RegionalAPI.resetSession()      // 次の通信から新しい識別情報を使う
        return summary()
    }

    /// 入っている識別情報を消す（証明書と鍵の両方）。
    static func remove() {
        let label = RegionalAPI.identityLabel
        for cls in [kSecClassIdentity, kSecClassCertificate, kSecClassKey] {
            let q: [String: Any] = [kSecClass as String: cls, kSecAttrLabel as String: label]
            SecItemDelete(q as CFDictionary)
        }
        RegionalAPI.resetSession()
    }
}

// MARK: - 起動引数からの取り込み（シミュレータでの確認用）

extension RegionalEnrollment {
    /// `-p12 <パス|base64> -p12pass <パスフレーズ>` が付いていたら、起動時に取り込む。
    ///
    /// **これは確認用の裏口**で、通常は設定画面の `UIDocumentPicker` から入れる。
    /// シミュレータだと Files に置くのが面倒なので、実機と同じ Keychain の経路を
    /// そのまま叩けるようにしてある。鍵そのものは引数で渡すだけで、リポジトリには入れない。
    static func importFromLaunchArgumentsIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-p12"), i + 1 < args.count else { return }
        let value = args[i + 1]
        var pass = ""
        if let j = args.firstIndex(of: "-p12pass"), j + 1 < args.count { pass = args[j + 1] }

        var data: Data? = nil
        if value.hasPrefix("/") {
            data = try? Data(contentsOf: URL(fileURLWithPath: value))
            if data == nil { print("[Enrollment] ファイルを読めません: \(value)") }
        } else {
            data = Data(base64Encoded: value)
        }
        guard let data else { return }
        do {
            let s = try importP12(data: data, passphrase: pass)
            print("[Enrollment] 取り込みました: \(s?.subject ?? "?") / isEnrolled=\(RegionalAPI.isEnrolled)")
        } catch {
            print("[Enrollment] 取り込めません: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        }
    }
}

// MARK: - PKCS#12 を使わない経路（実機の `SecPKCS12Import` が狭いため）

extension RegionalEnrollment {

    /// **鍵と証明書を別々に Keychain へ入れて、識別情報を OS に組ませる。**
    ///
    /// 罠（2026-11-29 実機）: `SecPKCS12Import` は **macOS / シミュレータでは通るのに
    /// 実機で落ちる**。シミュレータは母艦の Security.framework を使うので
    /// AES-256(PBES2) の `.p12` を開けるが、実機の実装は対応が狭く
    /// `errSecPkcs12VerifyFailure` を返す。「シミュレータで18本とも 200 だったのに
    /// 実機だけ証明書が入らない」はこれ。だから `.p12` を**唯一の経路にしない**。
    ///
    /// ここでは PKCS#1 の秘密鍵 PEM と証明書 PEM を直に読み、
    /// 同じラベルで両方を Keychain に入れる。公開鍵が一致する鍵と証明書が揃うと
    /// iOS が `kSecClassIdentity` を自分で作るので、`SecIdentity` として引ける。
    @discardableResult
    static func importPEM(certPEM: String, keyPEM: String) throws -> Summary? {
        guard let certDER = firstPEMBlock(certPEM, kind: "CERTIFICATE"),
              let cert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw Failure.cannotRead("証明書 PEM を読めません")
        }
        guard let keyDER = firstPEMBlock(keyPEM, kind: "RSA PRIVATE KEY") else {
            throw Failure.cannotRead("秘密鍵 PEM（PKCS#1）を読めません")
        }
        var keyErr: Unmanaged<CFError>?
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        guard let key = SecKeyCreateWithData(keyDER as CFData, attrs as CFDictionary, &keyErr) else {
            throw Failure.cannotRead("秘密鍵を作れません（\(keyErr?.takeRetainedValue().localizedDescription ?? "不明")）")
        }

        remove()

        let label = RegionalAPI.identityLabel
        let addKey: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: key,
            kSecAttrLabel as String: label,
            kSecAttrApplicationTag as String: Data(label.utf8),
        ]
        let ks = SecItemAdd(addKey as CFDictionary, nil)
        guard ks == errSecSuccess || ks == errSecDuplicateItem else { throw Failure.keychain(ks) }

        let addCert: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert,
            kSecAttrLabel as String: label,
        ]
        let cs = SecItemAdd(addCert as CFDictionary, nil)
        guard cs == errSecSuccess || cs == errSecDuplicateItem else { throw Failure.keychain(cs) }

        RegionalAPI.resetSession()
        guard let s = summary() else { throw Failure.noIdentity }
        return s
    }

    /// PEM の最初の `-----BEGIN <kind>-----` ブロックを DER にして返す。
    private static func firstPEMBlock(_ pem: String, kind: String) -> Data? {
        var body = ""
        var inside = false
        for line in pem.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.contains("BEGIN \(kind)") { inside = true; body = ""; continue }
            if line.contains("END \(kind)") { break }
            if inside { body += line.trimmingCharacters(in: .whitespaces) }
        }
        return body.isEmpty ? nil : Data(base64Encoded: body)
    }
}
