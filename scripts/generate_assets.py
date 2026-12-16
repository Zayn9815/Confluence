#!/usr/bin/env python3
"""
Deterministic AppIcon asset manager & renderer for Confluence (com.bilal.confluence).

Design: "Trading Vault" — 3D sculpted glossy vault case with warm amber-gold metallic
clasps, recessed midnight-navy hex-grid cavity, and a layered porcelain-white candlestick
breakout card:
  - Light / Any Appearance (`AppIcon-1024.png`): Royal Azure shell
  - Dark Appearance (`AppIcon-Dark-1024.png`): Midnight Navy shell

Pure Python stdlib for CI verification (`macos-latest` runs this script on every build).
Pass `--force` on a machine with `google-chrome`/`chromium` (or `rsvg-convert`) to
re-render both full-bleed opaque 1024x1024 PNGs from the canonical SVG source.
"""

from __future__ import annotations

import argparse
import json
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path

TONES = {
    "azure": {
        "shellTop": "#1498FF",
        "shellMid": "#0B66F0",
        "shellBot": "#0845C4",
        "shellLip": "#4BC0FF",
        "cavityTop": "#061C4D",
        "cavityBot": "#031030",
        "hexColor": "#2D7BFF",
        "backCard": "#C5DEFF",
    },
    "midnight": {
        "shellTop": "#123D85",
        "shellMid": "#0A2559",
        "shellBot": "#051436",
        "shellLip": "#2F7BF6",
        "cavityTop": "#030D24",
        "cavityBot": "#010715",
        "hexColor": "#1E56B0",
        "backCard": "#A6C8F8",
    },
}


def build_trading_vault_svg(tone_key: str) -> str:
    """Builds the canonical full-bleed square (1024x1024) Trading Vault SVG.
    iOS applies its own continuous squircle mask, so the canvas is full-bleed opaque."""
    t = TONES[tone_key]
    uid = tone_key
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="1024" height="1024">
  <defs>
    <linearGradient id="shell-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="{t['shellTop']}" />
      <stop offset="55%" stop-color="{t['shellMid']}" />
      <stop offset="100%" stop-color="{t['shellBot']}" />
    </linearGradient>

    <linearGradient id="shellLower-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="{t['shellMid']}" />
      <stop offset="100%" stop-color="{t['shellBot']}" />
    </linearGradient>

    <radialGradient id="cavity-{uid}" cx="50%" cy="35%" r="72%">
      <stop offset="0%" stop-color="{t['cavityTop']}" />
      <stop offset="100%" stop-color="{t['cavityBot']}" />
    </radialGradient>

    <pattern id="hex-{uid}" width="20" height="17.32" patternUnits="userSpaceOnUse">
      <polygon points="10,1 18.5,5.2 18.5,12.1 10,16.3 1.5,12.1 1.5,5.2"
               fill="{t['hexColor']}" fill-opacity="0.18" stroke="{t['hexColor']}" stroke-opacity="0.15" stroke-width="0.7" />
    </pattern>

    <linearGradient id="card-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" />
      <stop offset="70%" stop-color="#F3F8FF" />
      <stop offset="100%" stop-color="#DCEBFF" />
    </linearGradient>

    <linearGradient id="handle-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" />
      <stop offset="100%" stop-color="#B9D8FF" />
    </linearGradient>

    <linearGradient id="gold-{uid}" x1="20%" y1="0%" x2="80%" y2="100%">
      <stop offset="0%" stop-color="#FFE055" />
      <stop offset="50%" stop-color="#FFAE12" />
      <stop offset="100%" stop-color="#F07B00" />
    </linearGradient>

    <linearGradient id="bull-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#2DF2A6" />
      <stop offset="100%" stop-color="#00A66C" />
    </linearGradient>

    <linearGradient id="bear-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#FF788F" />
      <stop offset="100%" stop-color="#E63956" />
    </linearGradient>

    <linearGradient id="cyanBar-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#33CEFF" />
      <stop offset="100%" stop-color="#006BFF" />
    </linearGradient>

    <linearGradient id="trend-{uid}" x1="0%" y1="100%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#00D48E" />
      <stop offset="55%" stop-color="#00B0FF" />
      <stop offset="100%" stop-color="#35E6FF" />
    </linearGradient>

    <linearGradient id="area-{uid}" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop offset="0%" stop-color="#00C8FF" stop-opacity="0.24" />
      <stop offset="100%" stop-color="#00C8FF" stop-opacity="0" />
    </linearGradient>

    <filter id="cardDrop-{uid}" x="-15%" y="-15%" width="130%" height="135%">
      <feDropShadow dx="0" dy="6" stdDeviation="5" flood-color="#020B24" flood-opacity="0.45" />
    </filter>
    <filter id="claspDrop-{uid}" x="-20%" y="-20%" width="140%" height="145%">
      <feDropShadow dx="0" dy="4" stdDeviation="3.5" flood-color="#020B24" flood-opacity="0.42" />
    </filter>
    <filter id="soft-{uid}" x="-20%" y="-20%" width="140%" height="140%">
      <feDropShadow dx="0" dy="2" stdDeviation="2.5" flood-color="#020B24" flood-opacity="0.35" />
    </filter>
  </defs>

  <!-- Full-bleed 3D sculpted vault shell -->
  <rect width="200" height="200" fill="url(#shell-{uid})" />

  <!-- Subtle top glossy highlight -->
  <ellipse cx="100" cy="6" rx="95" ry="22" fill="rgba(255,255,255,0.16)" />

  <!-- Inner recessed dark-navy hex cavity -->
  <rect x="12" y="34" width="176" height="122" rx="34" fill="url(#cavity-{uid})" />
  <rect x="12" y="34" width="176" height="122" rx="34" fill="url(#hex-{uid})" opacity="0.88" />
  <rect x="12" y="34" width="176" height="122" rx="34" fill="none" stroke="{t['shellLip']}" stroke-width="2.5" opacity="0.58" />

  <!-- Top golden clasp receptors -->
  <g filter="url(#soft-{uid})">
    <rect x="46" y="13" width="24" height="14" rx="5" fill="url(#gold-{uid})" />
    <rect x="53" y="18" width="10" height="4" rx="2" fill="#A85500" />
    <rect x="130" y="13" width="24" height="14" rx="5" fill="url(#gold-{uid})" />
    <rect x="137" y="18" width="10" height="4" rx="2" fill="#A85500" />
  </g>

  <!-- Stacked back translucent ice card -->
  <rect x="40" y="42" width="120" height="84" rx="14" fill="{t['backCard']}" opacity="0.82" />

  <!-- Front glossy porcelain-white trading chart card -->
  <g filter="url(#cardDrop-{uid})">
    <rect x="28" y="52" width="144" height="100" rx="16" fill="url(#card-{uid})" />
    <!-- Chart grid lines -->
    <line x1="42" y1="80" x2="158" y2="80" stroke="#DCE8F8" stroke-width="1.2" />
    <line x1="42" y1="106" x2="158" y2="106" stroke="#DCE8F8" stroke-width="1.2" />
    <line x1="42" y1="132" x2="158" y2="132" stroke="#DCE8F8" stroke-width="1.2" />

    <!-- Soft cyan glow under breakout trend -->
    <path d="M 44 134 L 74 114 L 102 122 L 148 72 L 148 136 L 44 136 Z" fill="url(#area-{uid})" />

    <!-- 4 Chunky 3D Candlesticks -->
    <!-- Candle 1: Coral Bear -->
    <line x1="54" y1="100" x2="54" y2="136" stroke="#F04E6A" stroke-width="3.2" stroke-linecap="round" />
    <rect x="46" y="108" width="16" height="20" rx="5" fill="url(#bear-{uid})" />
    <!-- Candle 2: Emerald Bull -->
    <line x1="82" y1="88" x2="82" y2="130" stroke="#00B87C" stroke-width="3.2" stroke-linecap="round" />
    <rect x="74" y="96" width="16" height="26" rx="5" fill="url(#bull-{uid})" />
    <!-- Candle 3: Cobalt Pullback -->
    <line x1="110" y1="92" x2="110" y2="128" stroke="#1E78FF" stroke-width="3.2" stroke-linecap="round" />
    <rect x="102" y="100" width="16" height="20" rx="5" fill="url(#cyanBar-{uid})" />
    <!-- Candle 4: Tall Emerald Breakout -->
    <line x1="138" y1="62" x2="138" y2="118" stroke="#00C684" stroke-width="3.4" stroke-linecap="round" />
    <rect x="130" y="70" width="16" height="38" rx="5" fill="url(#bull-{uid})" />

    <!-- Sweeping breakout trend arrow -->
    <path d="M 44 128 C 72 118 106 102 152 64" fill="none" stroke="url(#trend-{uid})" stroke-width="4.5" stroke-linecap="round" />
    <path d="M 140 62 L 154 62 L 152 76" fill="none" stroke="#00A6FF" stroke-width="4.5" stroke-linecap="round" stroke-linejoin="round" />
  </g>

  <!-- Front 3D sculpted lower vault cradle lip -->
  <path d="M 0 112 C 12 132 30 144 54 144 L 146 144 C 170 144 188 132 200 112 L 200 200 L 0 200 Z"
        fill="url(#shellLower-{uid})" />
  <path d="M 4 118 C 18 136 34 145 56 145 L 144 145 C 166 145 182 136 196 118"
        fill="none" stroke="{t['shellLip']}" stroke-width="3" stroke-linecap="round" opacity="0.85" />

  <!-- Sculpted glossy ice-white bottom handle bar -->
  <g filter="url(#soft-{uid})">
    <path d="M 74 166 C 88 171 112 171 126 166 C 131 164 134 174 127 177 C 110 183 90 183 73 177 C 66 174 69 164 74 166 Z"
          fill="url(#handle-{uid})" />
    <circle cx="77" cy="171.5" r="2.2" fill="#0B357A" />
    <circle cx="123" cy="171.5" r="2.2" fill="#0B357A" />
  </g>

  <!-- Two warm amber-gold 3D metallic clasps gripping the front lip -->
  <g filter="url(#claspDrop-{uid})">
    <!-- Left clasp -->
    <rect x="44" y="138" width="24" height="44" rx="6" fill="url(#gold-{uid})" />
    <rect x="46" y="140" width="20" height="16" rx="4" fill="rgba(255,255,255,0.28)" />
    <rect x="52" y="156" width="8" height="10" rx="2.5" fill="#C45300" />
    <circle cx="56" cy="173" r="4" fill="#B55B00" />
    <circle cx="55.3" cy="172.3" r="1.5" fill="#FFD970" opacity="0.7" />
    <!-- Right clasp -->
    <rect x="132" y="138" width="24" height="44" rx="6" fill="url(#gold-{uid})" />
    <rect x="134" y="140" width="20" height="16" rx="4" fill="rgba(255,255,255,0.28)" />
    <rect x="140" y="156" width="8" height="10" rx="2.5" fill="#C45300" />
    <circle cx="144" cy="173" r="4" fill="#B55B00" />
    <circle cx="143.3" cy="172.3" r="1.5" fill="#FFD970" opacity="0.7" />
  </g>
</svg>
"""


def render_svg_to_opaque_png(svg_markup: str, out_path: Path, size: int = 1024) -> None:
    chrome = shutil.which("google-chrome") or shutil.which("chromium") or shutil.which("chromium-browser")
    rsvg = shutil.which("rsvg-convert")

    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        raw_png = tmp_dir / "raw.png"

        if chrome:
            html_path = tmp_dir / "icon.html"
            html_path.write_text(
                f"<!DOCTYPE html><html><body style='margin:0;padding:0;overflow:hidden;width:{size}px;height:{size}px;'>{svg_markup}</body></html>",
                encoding="utf-8",
            )
            subprocess.run(
                [
                    chrome,
                    "--headless=new",
                    "--disable-gpu",
                    "--no-sandbox",
                    "--hide-scrollbars",
                    f"--window-size={size},{size}",
                    f"--screenshot={raw_png}",
                    f"file://{html_path}",
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        elif rsvg:
            svg_path = tmp_dir / "icon.svg"
            svg_path.write_text(svg_markup, encoding="utf-8")
            subprocess.run(
                [rsvg, "-w", str(size), "-h", str(size), "-o", str(raw_png), str(svg_path)],
                check=True,
            )
        else:
            raise RuntimeError(
                f"Cannot render {out_path.name}: neither google-chrome/chromium nor rsvg-convert is installed."
            )

        out_path.parent.mkdir(parents=True, exist_ok=True)
        # Convert to opaque RGB PNG (no alpha channel) for Apple App Store / actool compliance
        try:
            from PIL import Image  # type: ignore

            with Image.open(raw_png) as img:
                rgb = img.convert("RGB")
                if rgb.size != (size, size):
                    rgb = rgb.resize((size, size), Image.Resampling.LANCZOS)
                rgb.save(out_path, format="PNG", optimize=True)
        except ImportError:
            # Copy raw render; verify_png below will reject RGBA (color_type=6) if Pillow is unavailable.
            shutil.copyfile(raw_png, out_path)


def verify_png(path: Path, expected_size: int = 1024) -> None:
    data = path.read_bytes()
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise ValueError(f"{path} is not a valid PNG file")
    width, height, bit_depth, color_type = struct.unpack(">IIBB", data[16:26])
    if width != expected_size or height != expected_size:
        raise ValueError(f"{path} has dimensions {width}x{height}, expected {expected_size}x{expected_size}")
    if bit_depth != 8 or color_type != 2:
        raise ValueError(
            f"{path} must be an opaque 8-bit RGB PNG (color_type=2) for iOS AppIcon compliance "
            f"(got bit_depth={bit_depth}, color_type={color_type})"
        )


def generate_app_icon(assets_dir: Path, force: bool = False) -> None:
    appicon_dir = assets_dir / "AppIcon.appiconset"
    appicon_dir.mkdir(parents=True, exist_ok=True)

    light_png = appicon_dir / "AppIcon-1024.png"
    dark_png = appicon_dir / "AppIcon-Dark-1024.png"

    if force or not light_png.exists():
        render_svg_to_opaque_png(build_trading_vault_svg("azure"), light_png, 1024)
    if force or not dark_png.exists():
        render_svg_to_opaque_png(build_trading_vault_svg("midnight"), dark_png, 1024)

    verify_png(light_png, 1024)
    verify_png(dark_png, 1024)

    contents = {
        "images": [
            {
                "filename": "AppIcon-1024.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            },
            {
                "appearances": [
                    {
                        "appearance": "luminosity",
                        "value": "dark",
                    }
                ],
                "filename": "AppIcon-Dark-1024.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            },
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (appicon_dir / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")

    root_contents = {"info": {"author": "xcode", "version": 1}}
    (assets_dir / "Contents.json").write_text(json.dumps(root_contents, indent=2) + "\n", encoding="utf-8")
    print(f"Verified AppIcon-1024.png (Azure Light) & AppIcon-Dark-1024.png (Midnight Dark) in {appicon_dir}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Generate or verify Confluence AppIcon assets.")
    parser.add_argument("--force", action="store_true", help="Re-render PNGs from canonical SVG source.")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    generate_app_icon(repo_root / "Confluence" / "Resources" / "Assets.xcassets", force=args.force)
