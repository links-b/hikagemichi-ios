import Foundation

/// Zstandard の復号だけ。`GET /v1/region` の本文（`application/zstd` の1フレーム）用。
///
/// **iOS の Compression / AppleArchive は zstd を扱えない**（LZFSE / LZ4 / LZMA /
/// ZLIB / Brotli / LZBITMAP だけ）。なので facebook/zstd v1.5.6 の復号専用
/// 単一ファイル（`Sources/vendor/zstd/zstddeclib.c`）を同梱している。
enum Zstd {
    enum Failure: Error, LocalizedError {
        case tooLarge(UInt64)
        case mismatch(expected: Int, got: Int)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .tooLarge(let n):            return "zstd の中身が大きすぎます（\(n) バイト）"
            case .mismatch(let e, let g):     return "zstd の中身が \(g) バイト（期待 \(e)）"
            case .failed(let m):              return "zstd を展開できません（\(m)）"
            }
        }
    }

    /// `expectedBytes` は**ヘッダから計算して確かめた後**の値を渡す。
    /// フレームが申告する長さがそれと違ったら、展開せずに落とす
    /// （壊れた本文や細工された本文で巨大な確保をしに行かないため）。
    static func decompress(_ data: Data, expectedBytes: Int) throws -> Data {
        guard expectedBytes > 0 else { throw Failure.mismatch(expected: expectedBytes, got: 0) }

        let declared: UInt64 = data.withUnsafeBytes { buf in
            ZSTD_getFrameContentSize(buf.baseAddress, buf.count)
        }
        let unknown = UInt64.max            // ZSTD_CONTENTSIZE_UNKNOWN
        let errorSize = UInt64.max - 1      // ZSTD_CONTENTSIZE_ERROR
        if declared == errorSize { throw Failure.failed("フレームヘッダが読めません") }
        if declared != unknown {
            guard declared == UInt64(expectedBytes) else {
                throw Failure.mismatch(expected: expectedBytes, got: Int(min(declared, UInt64(Int.max))))
            }
        }

        var out = Data(count: expectedBytes)
        let written: Int = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                ZSTD_decompress(dst.baseAddress, dst.count, src.baseAddress, src.count)
            }
        }
        if ZSTD_isError(written) != 0 {
            let name = ZSTD_getErrorName(written).map { String(cString: $0) } ?? "不明"
            throw Failure.failed(name)
        }
        guard written == expectedBytes else {
            throw Failure.mismatch(expected: expectedBytes, got: written)
        }
        return out
    }
}
