#!/usr/bin/env python3
"""PLATEAU LOD2 の建物 JSON を、アプリが起動時にそのまま memcpy で読める
固定長レコードのバイナリ (.hkmb) に変換する。

  python3 tools/plateau_to_bin.py \
      ~/links-hackathon/aws/lambda/buildings_plateau.json \
      Resources/buildings_plateau.hkmb

なぜバイナリか: 16MB の JSON を JSONDecoder に通すと iPhone 16 のシミュレータで
約 1.9 秒かかり、起動がその分そのまま遅れる（容量ではなくパース時間の問題）。
固定長にしておけば「Data を読んで memcpy 3回」で済み、実測 10ms 台になる。

書式（すべて little-endian）:
  0   : magic "HKMB"             (4 bytes)
  4   : version uint32 = 1
  8   : buildingCount uint32
  12  : vertexCount   uint32
  16  : minLat float64
  24  : minLon float64
  32  : maxLat float64
  40  : maxLon float64
  48  : heights   float32 * buildingCount          （m）
  +   : starts    uint32  * (buildingCount + 1)    （verts への先頭 index。末尾は総数）
  +   : bboxes    float32 * 4 * buildingCount      （minLat, minLon, maxLat, maxLon）
  +   : verts     int32 * 2 * vertexCount          （緯度・経度 × 1e6 の整数）

緯度経度を float32 で持つと経度 139.7 の分解能が約 1.1m しか無く輪郭がよれる。
1e6 倍の int32（micro degree）なら 139756191 で Int32 に収まり、約 0.1m で正確。
bbox だけは絞り込み用なので float32 で十分。
"""
import json
import struct
import sys
from pathlib import Path

MAGIC = b"HKMB"
VERSION = 1


def convert(src: Path, dst: Path) -> None:
    raw = json.loads(src.read_text())
    buildings = raw["buildings"] if isinstance(raw, dict) else raw

    heights = []
    starts = [0]
    bboxes = []
    verts = []

    skipped = 0
    for b in buildings:
        fp = b.get("footprint") or []
        h = float(b.get("height_m") or 0.0)
        # 3 点に満たない／高さ 0 の物は影を作れないので最初から外す
        ring = [(p[0], p[1]) for p in fp if len(p) >= 2]
        if len(ring) < 3 or h <= 0:
            skipped += 1
            continue
        # 閉じている（先頭と末尾が同じ）場合は末尾を落とす
        if len(ring) >= 4 and ring[0] == ring[-1]:
            ring = ring[:-1]
        if len(ring) < 3:
            skipped += 1
            continue
        lats = [p[0] for p in ring]
        lons = [p[1] for p in ring]
        heights.append(h)
        bboxes.extend((min(lats), min(lons), max(lats), max(lons)))
        for la, lo in ring:
            verts.append(int(round(la * 1e6)))
            verts.append(int(round(lo * 1e6)))
        starts.append(len(verts) // 2)

    n = len(heights)
    nv = len(verts) // 2
    all_lat = bboxes[0::4] + bboxes[2::4]
    all_lon = bboxes[1::4] + bboxes[3::4]

    out = bytearray()
    out += MAGIC
    out += struct.pack("<III", VERSION, n, nv)
    out += struct.pack("<dddd", min(all_lat), min(all_lon), max(all_lat), max(all_lon))
    out += struct.pack(f"<{n}f", *heights)
    out += struct.pack(f"<{n + 1}I", *starts)
    out += struct.pack(f"<{len(bboxes)}f", *bboxes)
    out += struct.pack(f"<{len(verts)}i", *verts)

    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(bytes(out))
    print(f"{src} ({src.stat().st_size:,} bytes)")
    print(f"  -> {dst} ({len(out):,} bytes)")
    print(f"  buildings={n:,} (skipped {skipped}) vertices={nv:,}")
    print(f"  bbox=({min(all_lat):.6f},{min(all_lon):.6f})-({max(all_lat):.6f},{max(all_lon):.6f})")
    print(f"  height={min(heights):.1f}..{max(heights):.1f} m")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    convert(Path(sys.argv[1]).expanduser(), Path(sys.argv[2]).expanduser())
