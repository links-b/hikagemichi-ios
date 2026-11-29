// zstd（Zstandard）の復号だけを単一ファイルで持ってきた物（`zstddeclib.c`）に
// Swift から触るための最小の宣言。
//
// なぜ同梱するか: iOS の Compression / AppleArchive は **zstd を扱えない**
// （LZFSE/LZ4/LZMA/ZLIB/Brotli/LZBITMAP だけ）。`GET /v1/region` の本文は
// `application/zstd` の1フレームなので、これが無いと生ラスタを一切読めない。
//
// zstddeclib.c は facebook/zstd v1.5.6 の
// `build/single_file_libs/create_single_file_decoder.sh` が生成する復号専用の1ファイル。
// **リポジトリには生成物が入っていない**ので、tarball を取って自分で生成する必要がある
// （raw.githubusercontent から直に落とすと 404 になる。README に書いた）。
// ライセンスは zstd 本体と同じ BSD-3-Clause（GPLv2 とのデュアル）。
#ifndef HKM_ZSTD_H
#define HKM_ZSTD_H

#include <stddef.h>

size_t ZSTD_decompress(void *dst, size_t dstCapacity, const void *src, size_t compressedSize);
unsigned long long ZSTD_getFrameContentSize(const void *src, size_t srcSize);
unsigned ZSTD_isError(size_t code);
const char *ZSTD_getErrorName(size_t code);

#endif
