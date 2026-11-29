#!/usr/bin/env python3
"""歩行グラフ（`aws/lambda/walkgraph.json`・1.4MB）をアプリ同梱のバイナリにする。

    python3 tools/walkgraph_to_bin.py [walkgraph.json] [-> Resources/walkgraph.hkmg]

なぜバイナリにするか: `JSONDecoder` で 33,311 ノード＋39,585 エッジを読むと
起動の一番混んでいる所に数百ミリ秒乗る（`buildings_plateau.hkmb` で同じ事を実測済み）。
固定長にしておけば `Data` を一度読んで `withUnsafeBytes` で見るだけで済む。

形（すべて little-endian）:

    magic      4B   "HKMG"
    version    u32  1
    nodeCount  u32
    edgeCount  u32
    bbox       f64 × 4   (minLat, minLon, maxLat, maxLon)
    sourceLen  u32 + UTF-8（出典の1行）
    nodes      nodeCount × (int32 lat_e6, int32 lon_e6)
    edges      edgeCount × (uint32 u, uint32 v, float32 length_m)

罠:
- 緯度経度は **1e-6 度の整数**（約 0.11m）で持つ。float32 で度を持つと
  東京の経度 139.7 では約 1e-5 度（1m 強）の誤差が出て、ノードが隣の道に乗る。
- `walkgraph.json` の `nodes` は **[緯度, 経度]** の順。GeoJSON ではない。
- エッジの長さは JSON に入っている値をそのまま使う（自分で測り直すと
  サーバ（route.py）と距離が変わって、発表資料の数字と合わなくなる）。
"""
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.dirname(HERE)
DEFAULT_SRC = os.path.expanduser("~/links-hackathon/aws/lambda/walkgraph.json")


def main(argv):
    src = argv[1] if len(argv) > 1 else DEFAULT_SRC
    dest = argv[2] if len(argv) > 2 else os.path.join(IOS, "Resources", "walkgraph.hkmg")
    with open(src, encoding="utf-8") as f:
        g = json.load(f)
    nodes = g["nodes"]
    edges = g["edges"]
    source = g.get("source", "OpenStreetMap")

    lats = [n[0] for n in nodes]
    lons = [n[1] for n in nodes]
    bbox = (min(lats), min(lons), max(lats), max(lons))

    sb = source.encode("utf-8")
    out = bytearray()
    out += b"HKMG"
    out += struct.pack("<III", 1, len(nodes), len(edges))
    out += struct.pack("<4d", *bbox)
    out += struct.pack("<I", len(sb)) + sb

    for la, lo in nodes:
        out += struct.pack("<ii", int(round(la * 1e6)), int(round(lo * 1e6)))

    bad = 0
    for u, v, w in edges:
        if not (0 <= u < len(nodes) and 0 <= v < len(nodes)):
            bad += 1
            continue
        out += struct.pack("<IIf", u, v, float(w))

    with open(dest, "wb") as f:
        f.write(out)
    print(f"{dest}: nodes={len(nodes)} edges={len(edges) - bad} "
          f"bytes={len(out)} bbox={bbox} source={source!r}")
    if bad:
        print(f"  ※ 範囲外のエッジ {bad} 本を落とした")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
