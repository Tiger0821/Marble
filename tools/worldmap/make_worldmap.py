#!/usr/bin/env python3
"""Makes the globe's map for Draw a Song: Sources/SongPickCore/WorldMapData.swift.

    python3 -I tools/worldmap/make_worldmap.py <ne_110m_admin_0_countries.zip> [--check-charts]

The map is Natural Earth's 1:110m countries (public domain, naturalearthdata.com). The globe is
N dots spread evenly over a sphere (a Fibonacci lattice); each dot on land gets the country it
falls in. Small places the 1:110m map leaves out get a single marker at a fixed spot.

--check-charts asks Apple's chart feed which of these countries have an Apple Music chart and
saves the answer to tools/worldmap/chart-countries.json (otherwise that file is reused).
Standard library only; the zip is read in memory, never unpacked.
"""
import base64
import json
import math
import os
import struct
import sys
import time
import urllib.request
import zipfile

N = 20000
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(REPO, "Sources", "SongPickCore", "WorldMapData.swift")
CHARTS = os.path.join(HERE, "chart-countries.json")

# Places too small for the 1:110m map, as (code, latitude, longitude).
EXTRA = [("hk", 22.32, 114.17), ("sg", 1.35, 103.82), ("mo", 22.20, 113.55), ("mt", 35.92, 14.41),
         ("bh", 26.07, 50.55), ("mu", -20.25, 57.55), ("mv", 3.20, 73.22), ("bb", 13.19, -59.54)]


def read_dbf(data):
    count = struct.unpack("<I", data[4:8])[0]
    header_len, record_len = struct.unpack("<HH", data[8:12])
    fields, pos = [], 32
    while data[pos] != 0x0D:
        name = data[pos:pos + 11].split(b"\0")[0].decode("ascii")
        fields.append((name, data[pos + 16]))
        pos += 32
    rows = []
    for i in range(count):
        rec = data[header_len + i * record_len: header_len + (i + 1) * record_len]
        off, row = 1, {}
        for name, size in fields:
            row[name] = rec[off:off + size].decode("utf-8", "replace").replace("\0", "").strip()
            off += size
        rows.append(row)
    return rows


def read_shp(data):
    shapes, pos = [], 100
    while pos < len(data):
        _, length = struct.unpack(">ii", data[pos:pos + 8])
        content = data[pos + 8: pos + 8 + length * 2]
        pos += 8 + length * 2
        kind = struct.unpack("<i", content[:4])[0]
        if kind != 5:
            shapes.append(None)
            continue
        box = struct.unpack("<4d", content[4:36])
        parts_n, points_n = struct.unpack("<ii", content[36:44])
        parts = list(struct.unpack("<%di" % parts_n, content[44:44 + 4 * parts_n]))
        base = 44 + 4 * parts_n
        pts = [struct.unpack("<2d", content[base + 16 * k: base + 16 * k + 16]) for k in range(points_n)]
        rings = [pts[a:b] for a, b in zip(parts, parts[1:] + [points_n])]
        shapes.append((box, rings))
    return shapes


def inside(lon, lat, rings):
    """Even-odd over every ring, so holes (a country inside another) work."""
    hit = False
    for ring in rings:
        j = len(ring) - 1
        for i in range(len(ring)):
            xi, yi = ring[i]
            xj, yj = ring[j]
            if (yi > lat) != (yj > lat) and lon < (xj - xi) * (lat - yi) / (yj - yi) + xi:
                hit = not hit
            j = i
    return hit


def lattice(i):
    """Must match Globe.point(_:) in Sources/SongPickCore/Globe.swift."""
    y = 1 - (i + 0.5) * 2 / N
    r = math.sqrt(max(0.0, 1 - y * y))
    t = math.pi * (3 - math.sqrt(5)) * i
    x, z = math.cos(t) * r, math.sin(t) * r
    return math.degrees(math.asin(y)), math.degrees(math.atan2(x, z))


def code_of(row):
    for key in ("ISO_A2_EH", "ISO_A2", "WB_A2"):
        c = row.get(key, "")
        if len(c) == 2 and c.isalpha():
            return c.lower()
    return None


def check_charts(codes):
    have = []
    for c in sorted(codes):
        url = "https://rss.marketingtools.apple.com/api/v2/%s/music/most-played/10/songs.json" % c
        req = urllib.request.Request(url, headers={"User-Agent": "Marble/1.0 (macOS live wallpaper)"})
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                feed = json.load(r).get("feed", {})
                if feed.get("results") and ("/%s/" % c) in feed.get("id", ""):
                    have.append(c)
        except Exception:
            pass
        time.sleep(0.15)
    with open(CHARTS, "w") as f:
        json.dump({"checked": time.strftime("%Y-%m-%d"), "countries": have}, f, indent=1)
    return have


def main():
    z = zipfile.ZipFile(sys.argv[1])
    names = z.namelist()
    shp = read_shp(z.read(next(n for n in names if n.endswith(".shp"))))
    rows = read_dbf(z.read(next(n for n in names if n.endswith(".dbf"))))
    countries = []  # (code, label lat, label lon, box, rings)
    for row, shape in zip(rows, shp):
        code = code_of(row)
        if not code or not shape:
            continue
        box, rings = shape
        try:
            lat, lon = float(row["LABEL_Y"]), float(row["LABEL_X"])
        except (KeyError, ValueError):
            lat, lon = (box[1] + box[3]) / 2, (box[0] + box[2]) / 2
        countries.append((code, lat, lon, box, rings))
    known = {c[0] for c in countries}
    extras = [e for e in EXTRA if e[0] not in known]
    codes = [c[0] for c in countries] + [e[0] for e in extras]

    if "--check-charts" in sys.argv or not os.path.exists(CHARTS):
        charts = set(check_charts(codes))
    else:
        charts = set(json.load(open(CHARTS))["countries"])

    dots = []  # (lattice index, country number)
    for i in range(N):
        lat, lon = lattice(i)
        for k, (_, _, _, box, rings) in enumerate(countries):
            if box[0] <= lon <= box[2] and box[1] <= lat <= box[3] and inside(lon, lat, rings):
                dots.append((i, k))
                break
    table = [(c[0], c[1], c[2]) for c in countries] + list(extras)
    assert len(table) < 256
    blob = b"".join(struct.pack("<HB", i, k) for i, k in dots)
    lines = []
    for code, lat, lon in table:
        lines.append('        Country(code: "%s", lat: %.2f, lon: %.2f, chart: %s),'
                     % (code, lat, lon, "true" if code in charts else "false"))
    b64 = base64.b64encode(blob).decode("ascii")
    chunks = [b64[i:i + 100] for i in range(0, len(b64), 100)]
    swift = (
        "// Generated by tools/worldmap/make_worldmap.py from Natural Earth's 1:110m countries\n"
        "// (public domain, naturalearthdata.com). Don't edit by hand.\n\n"
        "extension WorldMap {\n"
        "    /// Dots on the Fibonacci lattice (`Globe.count` points).\n"
        "    static let latticeCount = %d\n\n"
        "    /// Every country on the map, then small places shown as one marker. `chart`: Apple Music\n"
        "    /// has a chart there (checked %s).\n"
        "    static let table: [Country] = [\n%s\n    ]\n\n"
        "    /// Land dots: 3 bytes each, the lattice index (UInt16, little-endian) and the row in `table`.\n"
        "    static let dotsBase64 = \"\"\"\n%s\n\"\"\"\n"
        "}\n" % (N, json.load(open(CHARTS))["checked"], "\n".join(lines), "\n".join(chunks)))
    with open(OUT, "w") as f:
        f.write(swift)
    print("countries %d (+%d markers), with charts %d, land dots %d of %d, %d bytes"
          % (len(countries), len(extras), len([t for t in table if t[0] in charts]), len(dots), N, len(blob)))


if __name__ == "__main__":
    main()
