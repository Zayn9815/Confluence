#!/usr/bin/env python3
"""
Deterministic generator for Confluence v2.1 3D Holographic Sentiment Globe textures.
Outputs 2048x1024 equirectangular RGBA PNGs into Confluence/Resources/Textures/:
  - globe_continents_dots.png : Crisp champagne-gold & ivory dot-matrix continents + faint graticule
  - globe_emissive_glow.png   : Glowing emerald & gold global financial hubs + luminous great-circle arcs
Pure Python 3 standard library only (zero Pillow/numpy dependencies).
"""

import math
import os
import struct
import zlib

WIDTH = 2048
HEIGHT = 1024

OUT_DIR = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "Confluence",
    "Resources",
    "Textures",
)

# Simplified but recognizable world continent polygons in (lon, lat) degrees
CONTINENT_POLYGONS = [
    # North America
    [(-168, 66), (-160, 71), (-135, 70), (-110, 70), (-92, 63), (-80, 62),
     (-64, 60), (-54, 52), (-60, 45), (-67, 44), (-75, 35), (-81, 25),
     (-84, 30), (-90, 29), (-97, 26), (-96, 18), (-88, 16), (-83, 10),
     (-78, 8), (-85, 11), (-93, 15), (-105, 20), (-110, 24), (-117, 32),
     (-124, 41), (-125, 49), (-137, 58), (-150, 60), (-162, 56)],
    # Greenland
    [(-52, 60), (-42, 60), (-22, 70), (-18, 81), (-44, 83), (-62, 78), (-56, 68)],
    # South America
    [(-78, 9), (-71, 12), (-62, 10), (-50, 1), (-35, -6), (-38, -14),
     (-41, -22), (-48, -26), (-53, -34), (-62, -40), (-67, -50), (-69, -55),
     (-74, -52), (-73, -40), (-71, -30), (-71, -18), (-81, -5), (-80, 2)],
    # Europe
    [(-9, 36), (-9, 43), (-2, 43), (-5, 48), (2, 51), (8, 54), (10, 58),
     (5, 61), (15, 69), (28, 71), (42, 68), (58, 69), (60, 55), (48, 48),
     (38, 45), (29, 41), (23, 37), (16, 38), (12, 44), (6, 43), (0, 39)],
    # UK & Ireland
    [(-10, 51), (-6, 55), (-5, 58), (0, 58), (2, 52), (-5, 50)],
    # Africa
    [(-17, 15), (-13, 28), (-6, 36), (10, 37), (15, 32), (25, 32), (33, 31),
     (40, 18), (43, 12), (51, 11), (41, -2), (40, -15), (35, -24), (28, -33),
     (18, -34), (14, -22), (12, -12), (9, -2), (8, 4), (-2, 5), (-12, 7)],
    # Madagascar
    [(44, -25), (47, -25), (50, -14), (48, -12), (44, -18)],
    # Asia
    [(27, 41), (36, 36), (36, 31), (44, 13), (53, 16), (60, 22), (62, 25),
     (68, 23), (73, 19), (77, 8), (82, 16), (89, 22), (96, 16), (100, 7),
     (104, 2), (104, 10), (109, 13), (108, 21), (118, 24), (122, 31),
     (120, 38), (126, 35), (129, 41), (136, 44), (142, 54), (156, 52),
     (163, 60), (178, 66), (168, 70), (140, 73), (105, 77), (76, 73),
     (60, 69), (60, 55), (48, 48), (38, 45)],
    # Japan
    [(130, 31), (135, 34), (141, 36), (145, 44), (141, 45), (138, 39), (132, 35)],
    # Indonesia / Maritime SE Asia
    [(96, 5), (105, -6), (115, -8), (125, -8), (127, 1), (118, 5), (108, 2)],
    # Australia
    [(114, -22), (122, -17), (130, -12), (137, -15), (142, -11), (146, -19),
     (153, -27), (150, -37), (141, -38), (132, -32), (122, -34), (115, -34), (113, -26)],
    # New Zealand
    [(167, -46), (172, -43), (178, -37), (174, -35), (170, -42)],
]

# Major global financial liquidity centers: (lon, lat, color_kind)
FINANCIAL_HUBS = [
    (-74.0, 40.7, "gold"),    # New York
    (-87.6, 41.9, "emerald"), # Chicago
    (-122.4, 37.8, "emerald"),# San Francisco
    (-0.1, 51.5, "gold"),     # London
    (8.7, 50.1, "emerald"),   # Frankfurt
    (8.5, 47.4, "gold"),      # Zurich
    (55.3, 25.2, "gold"),     # Dubai
    (72.9, 19.1, "emerald"),  # Mumbai
    (103.8, 1.3, "emerald"),  # Singapore
    (114.2, 22.3, "gold"),    # Hong Kong
    (121.5, 31.2, "emerald"), # Shanghai
    (139.7, 35.7, "gold"),    # Tokyo
    (151.2, -33.9, "emerald"),# Sydney
    (-46.6, -23.5, "emerald"),# Sao Paulo
]

HUB_ARCS = [
    (0, 3),  # NY -> London
    (3, 6),  # London -> Dubai
    (6, 8),  # Dubai -> Singapore
    (8, 11), # Singapore -> Tokyo
    (11, 2), # Tokyo -> SF
    (3, 9),  # London -> HK
    (0, 13), # NY -> Sao Paulo
    (8, 12), # Singapore -> Sydney
    (4, 11), # Frankfurt -> Tokyo
]


def point_in_poly(lon: float, lat: float, poly) -> bool:
    inside = False
    n = len(poly)
    j = n - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if ((yi > lat) != (yj > lat)) and (
            lon < (xj - xi) * (lat - yi) / ((yj - yi) + 1e-12) + xi
        ):
            inside = not inside
        j = i
    return inside


def is_land(lon: float, lat: float) -> bool:
    for poly in CONTINENT_POLYGONS:
        if point_in_poly(lon, lat, poly):
            return True
    return False


def write_png_rgba(path: str, width: int, height: int, rgba: bytearray) -> None:
    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    stride = width * 4
    raw = bytearray()
    for y in range(height):
        raw.append(0)
        start = y * stride
        raw.extend(rgba[start : start + stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=6)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def blend_pixel(buf: bytearray, x: int, y: int, r: int, g: int, b: int, a: int) -> None:
    if x < 0 or x >= WIDTH or y < 0 or y >= HEIGHT or a <= 0:
        return
    idx = (y * WIDTH + x) * 4
    old_a = buf[idx + 3]
    if old_a == 0:
        buf[idx] = r
        buf[idx + 1] = g
        buf[idx + 2] = b
        buf[idx + 3] = min(255, a)
        return
    # Additive luminous blend for holographic dots & glows
    buf[idx] = min(255, int(buf[idx] + r * (a / 255.0)))
    buf[idx + 1] = min(255, int(buf[idx + 1] + g * (a / 255.0)))
    buf[idx + 2] = min(255, int(buf[idx + 2] + b * (a / 255.0)))
    buf[idx + 3] = min(255, old_a + a)


def draw_disc(buf: bytearray, cx: float, cy: float, radius: float, r: int, g: int, b: int, peak_a: int, soft: float = 1.6) -> None:
    x0 = max(0, int(math.floor(cx - radius)))
    x1 = min(WIDTH - 1, int(math.ceil(cx + radius)))
    y0 = max(0, int(math.floor(cy - radius)))
    y1 = min(HEIGHT - 1, int(math.ceil(cy + radius)))
    inv_r = 1.0 / max(radius, 0.001)
    for y in range(y0, y1 + 1):
        dy = (y - cy) * inv_r
        dy2 = dy * dy
        for x in range(x0, x1 + 1):
            dx = (x - cx) * inv_r
            d2 = dx * dx + dy2
            if d2 < 1.0:
                falloff = (1.0 - math.sqrt(d2)) ** soft
                a = int(peak_a * falloff)
                if a > 0:
                    blend_pixel(buf, x, y, r, g, b, a)


def lonlat_to_xy(lon: float, lat: float):
    x = ((lon + 180.0) / 360.0) * WIDTH
    y = ((90.0 - lat) / 180.0) * HEIGHT
    return x, y


def generate_textures() -> None:
    os.makedirs(OUT_DIR, exist_ok=True)
    diffuse = bytearray(WIDTH * HEIGHT * 4)
    emissive = bytearray(WIDTH * HEIGHT * 4)

    # 1. Deep dark obsidian ocean base with ultra-subtle latitude/longitude graticule
    for y in range(HEIGHT):
        is_lat_line = (y % 64 == 0)
        for x in range(WIDTH):
            idx = (y * WIDTH + x) * 4
            is_lon_line = (x % 64 == 0)
            if is_lat_line or is_lon_line:
                diffuse[idx] = 28
                diffuse[idx + 1] = 36
                diffuse[idx + 2] = 44
                diffuse[idx + 3] = 110
            else:
                diffuse[idx] = 5
                diffuse[idx + 1] = 8
                diffuse[idx + 2] = 13
                diffuse[idx + 3] = 195

    # 2. Equal-area dot-matrix continents (dense champagne-gold & emerald-tinted dots)
    lat_step = 2.0
    for lat_idx in range(-38, 42):
        lat = lat_idx * lat_step
        cos_lat = max(0.22, math.cos(math.radians(lat)))
        lon_step = lat_step / cos_lat
        lon = -180.0
        while lon < 180.0:
            if is_land(lon, lat):
                cx, cy = lonlat_to_xy(lon, lat)
                # Blend gold in northern/western hemispheres with emerald highlights near equator/Asia-Pacific
                t = 0.5 + 0.5 * math.sin(math.radians(lon * 1.3 + lat * 2.1))
                r = int(215 * t + 38 * (1.0 - t))
                g = int(186 * t + 224 * (1.0 - t))
                b = int(112 * t + 162 * (1.0 - t))
                draw_disc(diffuse, cx, cy, 3.6, r, g, b, 235, soft=1.15)
                draw_disc(emissive, cx, cy, 4.4, r, g, b, 155, soft=1.6)
            lon += lon_step

    # 3. Luminous financial hub nodes
    for lon, lat, kind in FINANCIAL_HUBS:
        cx, cy = lonlat_to_xy(lon, lat)
        if kind == "gold":
            draw_disc(emissive, cx, cy, 18.0, 245, 214, 142, 160, soft=2.2)
            draw_disc(emissive, cx, cy, 6.0, 255, 248, 224, 255, soft=1.0)
            draw_disc(diffuse, cx, cy, 5.5, 255, 244, 214, 255, soft=1.0)
        else:
            draw_disc(emissive, cx, cy, 18.0, 16, 229, 155, 165, soft=2.2)
            draw_disc(emissive, cx, cy, 6.0, 210, 255, 238, 255, soft=1.0)
            draw_disc(diffuse, cx, cy, 5.5, 180, 255, 228, 255, soft=1.0)

    # 4. Great-circle liquidity arcs connecting hubs
    for i_a, i_b in HUB_ARCS:
        lon1, lat1, _ = FINANCIAL_HUBS[i_a]
        lon2, lat2, _ = FINANCIAL_HUBS[i_b]
        # Convert to 3D unit vectors for slerp
        p1 = (
            math.cos(math.radians(lat1)) * math.cos(math.radians(lon1)),
            math.cos(math.radians(lat1)) * math.sin(math.radians(lon1)),
            math.sin(math.radians(lat1)),
        )
        p2 = (
            math.cos(math.radians(lat2)) * math.cos(math.radians(lon2)),
            math.cos(math.radians(lat2)) * math.sin(math.radians(lon2)),
            math.sin(math.radians(lat2)),
        )
        dot = max(-1.0, min(1.0, p1[0] * p2[0] + p1[1] * p2[1] + p1[2] * p2[2]))
        omega = math.acos(dot)
        sin_o = math.sin(omega)
        steps = 120
        for s in range(steps + 1):
            t = s / steps
            if sin_o < 1e-5:
                vx, vy, vz = p1
            else:
                w1 = math.sin((1.0 - t) * omega) / sin_o
                w2 = math.sin(t * omega) / sin_o
                vx = w1 * p1[0] + w2 * p2[0]
                vy = w1 * p1[1] + w2 * p2[1]
                vz = w1 * p1[2] + w2 * p2[2]
            lat = math.degrees(math.asin(max(-1.0, min(1.0, vz))))
            lon = math.degrees(math.atan2(vy, vx))
            cx, cy = lonlat_to_xy(lon, lat)
            draw_disc(emissive, cx, cy, 2.2, 230, 190, 104, 125, soft=1.4)

    diffuse_path = os.path.join(OUT_DIR, "globe_continents_dots.png")
    emissive_path = os.path.join(OUT_DIR, "globe_emissive_glow.png")
    write_png_rgba(diffuse_path, WIDTH, HEIGHT, diffuse)
    write_png_rgba(emissive_path, WIDTH, HEIGHT, emissive)
    print(f"Generated {diffuse_path} ({os.path.getsize(diffuse_path)} bytes)")
    print(f"Generated {emissive_path} ({os.path.getsize(emissive_path)} bytes)")


if __name__ == "__main__":
    generate_textures()
