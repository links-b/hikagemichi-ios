#!/usr/bin/env python3
"""hikagemichi-data の地点台帳を、アプリに同梱する検索用の1ファイルにまとめる。

出力: Resources/places_local.json
  {"generated_at":..., "entries":[{"n":名前,"s":正規化済み検索キー,"k":種別,"f":所属,"la":緯度,"lo":経度,"w":重み}]}

罠（README にも書いた）:
- `azabudai/*.json` はキーが **`lng`**。`lon` で引くと黙って None が入る（0 にもならない）。
  ここでは `lat`/`lng`/`lon` の3通りを見る。
- 正規化（NFKC → 小文字 → カタカナをひらがな → 記号と空白を落とす）は
  **Swift 側（PlaceIndex.normalize）と一字一句同じ規則**にしてある。片方だけ直すと検索が黙って0件になる。
- OSM の名前なし（`name: null`）は目的地として役に立たないので落とす。
  横断歩道・信号・階段も、名前があっても目的地にはしない。
"""
import json
import os
import sys
import unicodedata
from datetime import datetime, timezone, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.dirname(HERE)
DATA = os.environ.get("HKM_DATA", os.path.expanduser("~/links-hackathon/hikagemichi-data"))

# 目的地にしない OSM の種別（名前が付いていても案内の行き先にならない）
DROP_KINDS = {
    "highway=crossing", "highway=traffic_signals", "highway=steps",
    "highway=street_lamp", "highway=turning_circle", "highway=motorway_junction",
    "highway=secondary", "highway=primary", "highway=tertiary", "highway=residential",
    "highway=footway", "highway=service", "highway=path", "highway=trunk",
    "highway=unclassified", "highway=living_street", "highway=pedestrian",
    "barrier=gate", "entrance=yes",
}


def norm(s):
    """Swift の PlaceIndex.normalize と**一字一句同じ規則**。

    `str.isalnum()` のような言語ごとに揺れる判定は使わない（Python の isalnum は
    長音符「ー」を True にするが Swift の `isLetter` は Lm も True で、
    たまたま一致していても別の文字で必ずズレる）。残す字を直に並べる。
    """
    if not s:
        return ""
    s = unicodedata.normalize("NFKC", s).lower()
    out = []
    for ch in s:
        o = ord(ch)
        if 0x30A1 <= o <= 0x30F6:          # カタカナ → ひらがな
            out.append(chr(o - 0x60))
        elif 0x3041 <= o <= 0x3096:        # ひらがな
            out.append(ch)
        elif 0x4E00 <= o <= 0x9FFF or o == 0x3005:   # 漢字・々
            out.append(ch)
        elif 0x30FC == o:                  # 長音符
            out.append(ch)
        elif ("0" <= ch <= "9") or ("a" <= ch <= "z"):
            out.append(ch)
        # それ以外（空白・記号・中黒・絵文字）は落とす
    return "".join(out)


def kind_label(kind):
    if not kind:
        return ""
    table = {
        "amenity=restaurant": "飲食店", "amenity=cafe": "カフェ", "amenity=fast_food": "飲食店",
        "amenity=pub": "居酒屋", "amenity=bar": "バー", "amenity=place_of_worship": "寺社",
        "shop=convenience": "コンビニ", "building=yes": "建物", "highway=bus_stop": "バス停",
        "office=company": "オフィス", "tourism=information": "案内", "railway=station": "駅",
        "amenity=toilets": "トイレ", "amenity=pharmacy": "薬局", "amenity=bank": "銀行",
        "leisure=park": "公園", "amenity=hospital": "病院", "amenity=school": "学校",
        "store": "店", "landmark": "目印", "station": "駅", "park": "公園",
    }
    if kind in table:
        return table[kind]
    if "=" in kind:
        return kind.split("=", 1)[1].replace("_", " ")
    return kind


def load(name):
    p = os.path.join(DATA, name)
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def coord(d):
    lat = d.get("lat")
    lon = d.get("lng", d.get("lon"))
    if lat is None or lon is None:
        return None
    try:
        lat, lon = float(lat), float(lon)
    except (TypeError, ValueError):
        return None
    # 関東から外れた値は捨てる（経度と緯度の入れ替えがあれば必ずここで落ちる）
    if not (34.0 < lat < 37.0 and 138.0 < lon < 141.5):
        return None
    return lat, lon


def main():
    entries = []
    seen = set()

    def add(name, keys, kind, facility, la, lo, w):
        name = (name or "").strip()
        if not name:
            return
        s = "".join(dict.fromkeys(norm(k) for k in keys if k))
        if not s:
            return
        dedup = (norm(name), round(la, 5), round(lo, 5))
        if dedup in seen:
            return
        seen.add(dedup)
        e = {"n": name, "s": s, "la": round(la, 6), "lo": round(lo, 6), "w": w}
        if kind:
            e["k"] = kind
        if facility:
            e["f"] = facility
        entries.append(e)

    # 1. 麻布台まわりの地点台帳（手入力・公式サイト込み。いちばん強い）
    places = load("azabudai/places.json")["places"]
    for p in places:
        c = coord(p)
        if not c:
            continue
        keys = [p.get("name")] + list(p.get("aliases") or [])
        add(p.get("name"), keys, kind_label(p.get("kind")), None, c[0], c[1], 3)

    # 2. 館内の店舗・窓口（461件/17施設）。施設名も検索キーに混ぜる（「ヒルズ カフェ」で引けるように）
    shops = load("azabudai/shops_index.json")["shops"]
    for s in shops:
        c = coord(s)
        if not c:
            continue
        fac = s.get("facility_name")
        where = " ".join(x for x in [s.get("floor"), s.get("where")] if x)
        keys = [s.get("name"), s.get("yomi"), fac, s.get("genre")]
        label = s.get("genre") or "店"
        if where:
            label = f"{label}・{where}"
        add(s.get("name"), keys, label, fac, c[0], c[1], 2)

    # 3. OSM の名前つきの点（目印の素）
    lms = load("azabudai/osm_landmarks.json")["landmarks"]
    for l in lms:
        if not l.get("name"):
            continue
        if l.get("kind") in DROP_KINDS:
            continue
        c = coord(l)
        if not c:
            continue
        add(l["name"], [l["name"]], kind_label(l.get("kind")), None, c[0], c[1], 1)

    jst = timezone(timedelta(hours=9))
    out = {
        "generated_at": datetime.now(jst).isoformat(timespec="seconds"),
        "source": "hikagemichi-data azabudai/{places,shops_index,osm_landmarks}.json",
        "attribution": "© OpenStreetMap contributors（ODbL）／各施設の公式フロアマップ",
        "count": len(entries),
        "entries": entries,
    }
    dest = os.path.join(IOS, "Resources", "places_local.json")
    with open(dest, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print(f"{dest}: {len(entries)} 件 / {os.path.getsize(dest)} バイト")
    by_w = {}
    for e in entries:
        by_w[e["w"]] = by_w.get(e["w"], 0) + 1
    print("  重みごと:", dict(sorted(by_w.items(), reverse=True)))


if __name__ == "__main__":
    sys.exit(main())
