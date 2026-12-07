#!/usr/bin/env python3
"""Verifies JSON schema <-> Swift enum parity, Foundation-only SignalEngine imports,
and required .caf audio asset wiring before building Confluence."""

from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

FORBIDDEN_SIGNAL_ENGINE_IMPORTS = {
    "SwiftUI",
    "UIKit",
    "Combine",
    "AVFoundation",
    "CoreHaptics",
    "SwiftData",
    "WebKit",
}

REQUIRED_CAF_FILES = [
    "terminal_chime.caf",
    "sonar_pulse.caf",
    "vault_lock.caf",
    "trap_warning.caf",
    "news_release_ping.caf",
]


def check_signal_engine_imports() -> list[str]:
    errors: list[str] = []
    sources_dir = ROOT / "Packages" / "SignalEngine" / "Sources"
    for swift_file in sorted(sources_dir.rglob("*.swift")):
        text = swift_file.read_text(encoding="utf-8")
        for line_no, line in enumerate(text.splitlines(), start=1):
            m = re.match(r"^\s*(?:@(?:_exported|preconcurrency|testable|_implementationOnly|_weakLinked|_spi\([^)]*\))\s+)*(?:(?:public|internal|package|fileprivate|private)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z0-9_]+)", line)
            if m and m.group(1) in FORBIDDEN_SIGNAL_ENGINE_IMPORTS:
                errors.append(
                    f"{swift_file.relative_to(ROOT)}:{line_no}: forbidden UI/framework import '{m.group(1)}' in SignalEngine"
                )
    return errors


def check_schema_enum_parity() -> list[str]:
    errors: list[str] = []
    schemas_dir = ROOT / "Specs" / "schemas"
    required_schemas = [
        "candle.schema.json",
        "economic_event.schema.json",
        "reflex_judgment.schema.json",
        "signal.schema.json",
    ]

    parsed: dict[str, dict] = {}
    for name in required_schemas:
        p = schemas_dir / name
        if not p.exists():
            errors.append(f"Missing required schema file Specs/schemas/{name}")
            continue
        try:
            doc = json.loads(p.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"Invalid JSON in Specs/schemas/{name}: {exc}")
            continue
        if not isinstance(doc, dict) or not doc.get("title") or not isinstance(doc.get("properties"), dict):
            errors.append(f"Specs/schemas/{name} missing required 'title' or 'properties' object")
            continue
        parsed[name] = doc

    # 1. signal.schema.json enum & narrative parity
    if "signal.schema.json" in parsed:
        props = parsed["signal.schema.json"].get("properties", {})
        expected_enums = {
            "marketClass": ["crypto", "forex", "metals", "indices", "stocks"],
            "timeframe": ["15m", "30m", "1h", "4h", "1d"],
            "htfTimeframe": ["15m", "30m", "1h", "4h", "1d"],
            "category": ["STRONG_SIGNAL", "WEAK_SIGNAL", "TRAP_ALERT"],
            "direction": ["long", "short", "neutral"],
            "trapDirection": ["BULL TRAP", "BEAR TRAP", None],
            "riskState": ["safe", "near_limit", "reduce"],
        }
        for key, expected in expected_enums.items():
            actual = props.get(key, {}).get("enum")
            if actual != expected:
                errors.append(
                    f"Specs/schemas/signal.schema.json property '{key}' enum mismatch: expected {expected}, got {actual}"
                )
        if "narrative" not in props:
            errors.append("Specs/schemas/signal.schema.json missing optional 'narrative' property matching SignalNarrative")

    # 2. candle.schema.json required closed OHLC fields
    if "candle.schema.json" in parsed:
        candle_req = set(parsed["candle.schema.json"].get("required", []))
        for field in ("openTimeEpochSeconds", "closeTimeEpochSeconds", "open", "high", "low", "close", "isClosed"):
            if field not in candle_req:
                errors.append(f"Specs/schemas/candle.schema.json missing required field '{field}'")

    # 3. economic_event.schema.json null-safe actual & timeMode enum
    if "economic_event.schema.json" in parsed:
        e_props = parsed["economic_event.schema.json"].get("properties", {})
        if e_props.get("actual", {}).get("type") != ["number", "null"]:
            errors.append("Specs/schemas/economic_event.schema.json 'actual' must allow null")
        if e_props.get("timeMode", {}).get("enum") != ["exact", "date", "notime", "tentative"]:
            errors.append("Specs/schemas/economic_event.schema.json 'timeMode' enum mismatch")

    # 4. reflex_judgment.schema.json strict schema
    if "reflex_judgment.schema.json" in parsed:
        rj = parsed["reflex_judgment.schema.json"]
        if rj.get("additionalProperties") is not False:
            errors.append("Specs/schemas/reflex_judgment.schema.json must enforce additionalProperties: false")
        rj_props = rj.get("properties", {})
        if rj_props.get("risk_state", {}).get("enum") != ["safe", "near_limit", "reduce"]:
            errors.append("Specs/schemas/reflex_judgment.schema.json 'risk_state' enum mismatch")

    # Verify Swift TrapDirection raw values match schema
    trap_models = (ROOT / "Packages" / "SignalEngine" / "Sources" / "SignalEngine" / "Models" / "TrapModels.swift").read_text(encoding="utf-8")
    for raw in ("BULL TRAP", "BEAR TRAP"):
        if f'"{raw}"' not in trap_models:
            errors.append(f"TrapModels.swift missing TrapDirection raw value '{raw}'")

    return errors


def check_caf_sound_wiring() -> list[str]:
    errors: list[str] = []
    project_yml = (ROOT / "project.yml").read_text(encoding="utf-8")
    for caf in REQUIRED_CAF_FILES:
        if caf not in project_yml:
            errors.append(f"project.yml missing audio resource wiring for {caf}")
    return errors


def check_removed_globe_artifacts() -> list[str]:
    errors: list[str] = []
    forbidden_paths = [
        ROOT / "Confluence" / "UI" / "Components" / "HolographicSentimentGlobeView.swift",
        ROOT / "Confluence" / "Resources" / "Textures" / "globe_continents_dots.png",
        ROOT / "Confluence" / "Resources" / "Textures" / "globe_emissive_glow.png",
        ROOT / "scripts" / "generate_globe_textures.py",
    ]
    for p in forbidden_paths:
        if p.exists():
            errors.append(f"Removed 3D globe artifact still exists: {p.relative_to(ROOT)}")

    for cfg in (ROOT / "project.yml", ROOT / ".github" / "workflows" / "build-ipa.yml"):
        if cfg.exists():
            text = cfg.read_text(encoding="utf-8")
            for token in ("globe_continents_dots", "globe_emissive_glow", "generate_globe_textures"):
                if token in text:
                    errors.append(f"{cfg.relative_to(ROOT)} still references removed 3D globe token '{token}'")

    app_dir = ROOT / "Confluence"
    for swift_file in sorted(app_dir.rglob("*.swift")):
        text = swift_file.read_text(encoding="utf-8")
        if "HolographicSentimentGlobe" in text or "globe_continents_dots" in text:
            errors.append(f"{swift_file.relative_to(ROOT)} still references removed 3D globe")

    return errors


def main() -> int:
    errors = []
    errors.extend(check_signal_engine_imports())
    errors.extend(check_schema_enum_parity())
    errors.extend(check_caf_sound_wiring())
    errors.extend(check_removed_globe_artifacts())

    if errors:
        print("CI Hygiene / Schema Parity Verification FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("CI Hygiene & Schema Parity Verification PASSED (Foundation-only SignalEngine, all 4 JSON schemas, .caf wiring, zero 3D globe remnants).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
