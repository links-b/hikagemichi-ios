import SwiftUI
import UniformTypeIdentifiers

/// チームの本番 API に繋ぐための設定（クライアント証明書の取り込みとホスト名）。
///
/// ここで**サーバ証明書の検証は一切緩めない**。ルートCAの信頼は OS 側
/// （構成プロファイル／設定 > 一般 > 情報 > 証明書信頼設定）の仕事。
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    /// AirDrop や「ファイル」から `.p12` を開いた時に、その URL を持って開かれる。
    var incomingP12: URL? = nil

    @State private var summary: RegionalEnrollment.Summary? = RegionalEnrollment.summary()
    @State private var showPicker = false
    @State private var pickedURL: URL? = nil
    @State private var passphrase = ""
    @State private var message: String? = nil
    @State private var isError = false
    @State private var host: String = RegionalAPI.host
    @State private var telemetry: Bool = RegionalAPI.telemetryOptIn
    @State private var probing = false
    @State private var probeResult: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                enrollmentSection
                hostSection
                probeSection
                telemetrySection
                Section("この端末のデータ（計算はしない）") {
                    LabeledContent("散歩コース（同梱）",
                                   value: "\(CourseRepository.shared.courses.count) 本")
                    LabeledContent("建物（PLATEAU）",
                                   value: CourseRepository.shared.buildingsCount.map { "\($0) 棟" } ?? "未読み込み")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }
            .task {
                // AirDrop/ファイルから開かれた時は、選ぶ手間を飛ばして
                // そのままパスフレーズの入力に進む
                if let incomingP12, pickedURL == nil { pickedURL = incomingP12 }
            }
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: Self.p12Types,
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): pickedURL = urls.first
                case .failure(let e):
                    isError = true
                    message = "ファイルを選べませんでした（\(e.localizedDescription)）"
                }
            }
        }
    }

    /// `.p12` は `UTType.pkcs12`。`.cer` や `.mobileconfig` を選ばれても読めないので型で絞る。
    private static var p12Types: [UTType] {
        var t: [UTType] = [.pkcs12]
        if let p = UTType(filenameExtension: "p12") { t.append(p) }
        if let p = UTType(filenameExtension: "pfx") { t.append(p) }
        return t
    }

    // MARK: - 証明書

    private var enrollmentSection: some View {
        Section("クライアント証明書（mTLS）") {
            if let summary {
                LabeledContent("入っています", value: summary.subject)
                Text(summary.expiryText)
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
                Button(role: .destructive) {
                    RegionalEnrollment.remove()
                    self.summary = nil
                    message = "証明書を消しました（第二候補の自前AWSに戻ります）"
                    isError = false
                } label: { Text("この証明書を消す") }
            } else {
                Text("入っていません。チームAPIは使わず、自前AWS→同梱データで動きます。")
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
            }

            Button {
                showPicker = true
            } label: {
                Label(pickedURL == nil ? ".p12 を選ぶ" : (pickedURL?.lastPathComponent ?? ".p12"),
                      systemImage: "doc.badge.plus")
            }
            .accessibilityLabel("クライアント証明書のファイルを選ぶ")

            if pickedURL != nil {
                SecureField("パスフレーズ", text: $passphrase)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    importNow()
                } label: { Text("取り込む").font(.body.weight(.semibold)) }
                .disabled(passphrase.isEmpty)
            }

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(isError ? Color.red : Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("ルートCAの信頼はこのアプリでは足しません。構成プロファイル、または"
                 + "設定 > 一般 > 情報 > 証明書信頼設定 で有効にしてください。")
                .font(.caption).foregroundStyle(Color(white: 0.45))
        }
    }

    private func importNow() {
        guard let url = pickedURL else { return }
        do {
            summary = try RegionalEnrollment.importP12(at: url, passphrase: passphrase)
            isError = false
            message = RegionalAPI.isEnrolled
                ? "取り込みました。次の検索からチームAPIを第一候補にします。"
                : "取り込めましたが、Keychain から引けません（ラベルを確認してください）"
            passphrase = ""
            pickedURL = nil
        } catch {
            isError = true
            message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    // MARK: - ホスト名

    private var hostSection: some View {
        Section("API のホスト名") {
            TextField("ホスト名", text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onSubmit { RegionalAPI.host = host; host = RegionalAPI.host }
            HStack {
                Button("保存") { RegionalAPI.host = host; host = RegionalAPI.host }
                Spacer()
                Button("既定に戻す") { RegionalAPI.host = RegionalAPI.defaultHost; host = RegionalAPI.host }
            }
            Text("既定は \(RegionalAPI.defaultHost)。ホストを変えてもサーバ証明書の検証は緩めません"
                 + "（名前が合わない証明書ならつながらないのが正しい）。iOS には curl の --connect-to に"
                 + "当たる仕組みが無いので、DNS か 証明書の SAN のどちらかを先方に用意してもらう必要があります。")
                .font(.caption).foregroundStyle(Color(white: 0.45))
        }
    }

    // MARK: - つながるか試す

    private var probeSection: some View {
        Section("つながるか試す") {
            LabeledContent("いまの段", value: RegionalAPI.stageLabel)
            Button {
                probing = true
                probeResult = nil
                Task {
                    defer { probing = false }
                    do {
                        let s = try await RegionalAPI.snapshots()
                        probeResult = "OK: スロット \(s.slots_utc.count) 本・最新 \(s.latest ?? "なし")"
                    } catch {
                        // 「繋がりません」で終わらせない。理由を3つに分けて出す
                        let f = (error as? RegionalAPI.Failure) ?? RegionalAPI.classify(error)
                        probeResult = "NG: " + f.description
                    }
                }
            } label: {
                HStack {
                    Text("GET /v1/snapshots")
                    if probing { Spacer(); ProgressView().controlSize(.mini) }
                }
            }
            if let probeResult {
                Text(probeResult)
                    .font(.footnote)
                    .foregroundStyle(probeResult.hasPrefix("OK") ? Theme.inkSecondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var telemetrySection: some View {
        Section("任意の送信（既定は切）") {
            Toggle("2km 粒度の位置と検索の集計を送る", isOn: $telemetry)
                .onChange(of: telemetry) { _, v in RegionalAPI.telemetryOptIn = v }
            Text("入れた時だけ POST /v1/telemetry を送ります（1m のセルを 2,000 で割った粗い番号だけ。"
                 + "正確な座標・端末の識別子は送りません）。")
                .font(.caption).foregroundStyle(Color(white: 0.45))
        }
    }
}
