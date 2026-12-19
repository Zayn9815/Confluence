#!/usr/bin/env python3
"""Verifies Confluence JSON Schema <-> Swift model parity, Foundation-only
SignalEngine imports, .caf audio wiring, dead dependency/asset & Info.plist
secret hygiene, and validates Swift-emitted JSON fixtures against Draft 2020-12
JSON Schemas using 100% pure Python stdlib (zero third-party dependencies).
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parent.parent
SIGNAL_ENGINE_SOURCES = ROOT / "Packages" / "SignalEngine" / "Sources" / "SignalEngine"
SCHEMAS_DIR = ROOT / "Specs" / "schemas"

SCHEMA_FILES = (
    "candle.schema.json",
    "economic_event.schema.json",
    "reflex_judgment.schema.json",
    "signal.schema.json",
)

FORBIDDEN_SIGNAL_ENGINE_IMPORTS = {
    "Accelerate",
    "SwiftUI",
    "UIKit",
    "Combine",
    "AVFoundation",
    "CoreHaptics",
    "SwiftData",
    "WebKit",
}

REQUIRED_CAF_FILES = (
    "terminal_chime.caf",
    "sonar_pulse.caf",
    "vault_lock.caf",
    "trap_warning.caf",
    "news_release_ping.caf",
)

FORBIDDEN_PROJECT_YML_PATTERNS = (
    (re.compile(r"\bEmergeTools\b|\bPow\b"), "deleted EmergeTools/Pow dependency"),
    (re.compile(r"\bDGCharts\b|\bChartsOrg\b"), "deleted DGCharts dependency"),
    (re.compile(r"\bCandleKit\b"), "deleted CandleKit dependency"),
    (re.compile(r"\bLightweightCharts\b"), "deleted LightweightCharts dependency"),
    (re.compile(r"\bSwiftTradingView\b"), "deleted external SwiftTradingView dependency"),
    (re.compile(r"globe_continents_dots\.png|globe_emissive_glow\.png"), "deleted 3D globe PNG texture"),
    (re.compile(r"generate_globe_textures\.py"), "deleted 3D globe texture generator"),
)

FORBIDDEN_REPO_ASSETS = (
    "scripts/generate_globe_textures.py",
    "Confluence/Resources/Textures/globe_continents_dots.png",
    "Confluence/Resources/Textures/globe_emissive_glow.png",
    "Confluence/Resources/globe_continents_dots.png",
    "Confluence/Resources/globe_emissive_glow.png",
    "Confluence/UI/Components/HolographicSentimentGlobeView.swift",
)

SECRET_TOKEN_REGEX = re.compile(
    r"(ConfluenceDefaultTwelveDataKey|AIza[0-9A-Za-z_-]{20,}|sk-(?:or-)?[0-9A-Za-z_-]{16,}|gsk_[0-9A-Za-z_-]{16,})"
)
HEX_SECRET_STRING_REGEX = re.compile(r"<string>\s*[0-9a-fA-F]{32,}\s*</string>")

# ---------------------------------------------------------------------------
# Pure-Python Swift Source Extractors (Comment/String/Brace-Aware)
# ---------------------------------------------------------------------------


def _strip_swift_comments(text: str) -> str:
    """Strips Swift // and nested /* ... */ comments while preserving string literals and newlines."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_string = False
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            else:
                if ch == "\n":
                    out.append("\n")
                i += 1
            continue
        if in_string:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _find_matching_brace(text: str, open_index: int) -> int:
    """Given the index of '{' in comment-stripped Swift code, returns the index of matching '}'."""
    depth = 0
    in_string = False
    i = open_index
    n = len(text)
    while i < n:
        ch = text[i]
        if in_string:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError("Unbalanced '{' while parsing Swift source")


def _extract_swift_type_body(text: str, kind: str, type_name: str) -> str:
    """Extracts the inner body of a Swift `struct` or `enum` declaration."""
    stripped = _strip_swift_comments(text)
    pattern = re.compile(
        rf"(?:^|\n)\s*(?:(?:public|internal|private|fileprivate|package|indirect)\s+)*{kind}\s+{re.escape(type_name)}\b[^{{]*\{{",
        re.MULTILINE,
    )
    m = pattern.search(stripped)
    if not m:
        raise ValueError(f"Could not locate Swift '{kind} {type_name}'")
    open_idx = m.end() - 1
    close_idx = _find_matching_brace(stripped, open_idx)
    return stripped[open_idx + 1 : close_idx]


def _extract_top_level_body(body: str) -> str:
    """Replaces nested `{ ... }` blocks inside a Swift type body with `{}` so only depth-0 declarations remain."""
    out: list[str] = []
    depth = 0
    in_string = False
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if in_string:
            if depth == 0:
                out.append(ch)
            if ch == "\\" and i + 1 < n:
                if depth == 0:
                    out.append(body[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
            if depth == 0:
                out.append(ch)
            i += 1
            continue
        if ch == "{":
            if depth == 0:
                out.append("{}")
            depth += 1
            i += 1
            continue
        if ch == "}":
            depth = max(0, depth - 1)
            i += 1
            continue
        if depth == 0:
            out.append(ch)
        i += 1
    return "".join(out)


def _split_csv_respecting_quotes(segment: str) -> list[str]:
    parts: list[str] = []
    buf: list[str] = []
    in_string = False
    i = 0
    n = len(segment)
    while i < n:
        ch = segment[i]
        if in_string:
            buf.append(ch)
            if ch == "\\" and i + 1 < n:
                buf.append(segment[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
            buf.append(ch)
        elif ch == ",":
            item = "".join(buf).strip()
            if item:
                parts.append(item)
            buf = []
        else:
            buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def parse_swift_string_enum(file_path: pathlib.Path, type_path: tuple[str, ...]) -> list[str]:
    """Parses exact ordered raw string values from a Swift `enum ... : String` (supports nested enums)."""
    text = file_path.read_text(encoding="utf-8")
    scope = text
    for parent in type_path[:-1]:
        scope = _extract_swift_type_body(scope, "(?:struct|enum|class)", parent)
    enum_body = _extract_swift_type_body(scope, "enum", type_path[-1])
    top_level = _extract_top_level_body(enum_body)

    raw_values: list[str] = []
    for line in top_level.splitlines():
        m = re.match(r"^\s*case\s+(.+)$", line)
        if not m:
            continue
        for item in _split_csv_respecting_quotes(m.group(1)):
            m_case = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)(?:\s*=\s*"((?:[^"\\]|\\.)*)")?$', item)
            if not m_case:
                continue
            case_name, explicit_raw = m_case.group(1), m_case.group(2)
            raw_values.append(explicit_raw if explicit_raw is not None else case_name)
    if not raw_values:
        raise ValueError(f"Parsed 0 enum cases for {'.'.join(type_path)} in {file_path.relative_to(ROOT)}")
    return raw_values


def parse_swift_struct_schema_fields(
    file_path: pathlib.Path,
    struct_name: str,
) -> tuple[list[str], list[str], list[str], list[str]]:
    """Extracts (all_json_keys, non_optional_json_keys, optional_json_keys, errors) for a Codable Swift struct."""
    errors: list[str] = []
    text = file_path.read_text(encoding="utf-8")
    struct_body = _extract_swift_type_body(text, "struct", struct_name)

    # 1. Parse explicit CodingKeys mapping if present inside this struct
    coding_keys_map: dict[str, str] | None = None
    try:
        ck_body = _extract_swift_type_body(struct_body, "enum", "CodingKeys")
        coding_keys_map = {}
        ck_top = _extract_top_level_body(ck_body)
        for line in ck_top.splitlines():
            m = re.match(r"^\s*case\s+(.+)$", line)
            if not m:
                continue
            for item in _split_csv_respecting_quotes(m.group(1)):
                m_case = re.match(r'^([A-Za-z_][A-Za-z0-9_]*)(?:\s*=\s*"((?:[^"\\]|\\.)*)")?$', item)
                if m_case:
                    swift_name, raw_name = m_case.group(1), m_case.group(2)
                    coding_keys_map[swift_name] = raw_name if raw_name is not None else swift_name
    except ValueError:
        coding_keys_map = None

    # 2. Parse stored instance properties at depth 0 (excluding static/class and computed `var ... {}`)
    top_level = _extract_top_level_body(struct_body)
    stored_props: list[tuple[str, bool]] = []
    prop_re = re.compile(
        r"^\s*(?:(?:public|internal|private|fileprivate|package)\s+)*"
        r"(let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.+)$"
    )
    for raw_line in top_level.splitlines():
        line = raw_line.strip()
        if not line or re.match(r"^(?:public|internal|private|fileprivate|package)?\s*(?:static|class)\b", line):
            continue
        m = prop_re.match(line)
        if not m:
            continue
        keyword, prop_name, rest = m.group(1), m.group(2), m.group(3).strip()
        # Computed properties appear as `var foo: Bar {}` after _extract_top_level_body
        if keyword == "var" and "{}" in rest:
            continue
        # Strip default value assignment (`= ...`) if any
        type_part = rest.split("=", 1)[0].strip()
        is_optional = type_part.endswith("?") or type_part.startswith("Optional<")
        stored_props.append((prop_name, is_optional))

    if not stored_props:
        raise ValueError(f"Parsed 0 stored properties for struct {struct_name} in {file_path.relative_to(ROOT)}")

    stored_by_name = dict(stored_props)
    if coding_keys_map is not None:
        missing_in_ck = [name for name, _ in stored_props if name not in coding_keys_map]
        unknown_in_ck = [name for name in coding_keys_map if name not in stored_by_name]
        if missing_in_ck:
            errors.append(f"{struct_name}: stored properties missing from CodingKeys: {missing_in_ck}")
        if unknown_in_ck:
            errors.append(f"{struct_name}: CodingKeys entries without stored property: {unknown_in_ck}")
        ordered_pairs = [
            (coding_keys_map[name], stored_by_name[name])
            for name in coding_keys_map
            if name in stored_by_name
        ]
    else:
        ordered_pairs = stored_props

    all_keys = [k for k, _ in ordered_pairs]
    non_optional = [k for k, is_opt in ordered_pairs if not is_opt]
    optional = [k for k, is_opt in ordered_pairs if is_opt]
    return all_keys, non_optional, optional, errors


def _extract_swift_set_literals(file_path: pathlib.Path, var_name: str) -> list[str]:
    text = _strip_swift_comments(file_path.read_text(encoding="utf-8"))
    m = re.search(rf"\blet\s+{re.escape(var_name)}\s*:\s*Set<String>\s*=\s*\[([^\]]+)\]", text)
    if not m:
        raise ValueError(f"Could not find `let {var_name}: Set<String> = [...]` in {file_path.relative_to(ROOT)}")
    return re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1))


# ---------------------------------------------------------------------------
# Pure-Python JSON Schema Draft 2020-12 Subset Validator
# ---------------------------------------------------------------------------


def _matches_json_type(value: Any, expected_type: str) -> bool:
    if expected_type == "null":
        return value is None
    if expected_type == "boolean":
        return isinstance(value, bool)
    if expected_type == "integer":
        if isinstance(value, bool):
            return False
        if isinstance(value, int):
            return True
        if isinstance(value, float):
            return math.isfinite(value) and value.is_integer()
        return False
    if expected_type == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)
    if expected_type == "string":
        return isinstance(value, str)
    if expected_type == "array":
        return isinstance(value, list)
    if expected_type == "object":
        return isinstance(value, dict)
    return False


def _enum_equals(value: Any, candidate: Any) -> bool:
    # Distinguish Python bool from int (`True == 1` in Python!)
    if isinstance(value, bool) != isinstance(candidate, bool):
        return False
    if (value is None) != (candidate is None):
        return False
    return value == candidate


def _resolve_ref(
    ref: str,
    schemas_by_filename: dict[str, dict[str, Any]],
    current_schema: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any]]:
    if ref.startswith("#"):
        target_root = current_schema
        pointer = ref[1:]
    elif "#" in ref:
        file_part, pointer = ref.split("#", 1)
        if file_part not in schemas_by_filename:
            raise ValueError(f"Unresolved $ref schema file '{ref}'")
        target_root = schemas_by_filename[file_part]
    else:
        if ref not in schemas_by_filename:
            raise ValueError(f"Unresolved $ref schema file '{ref}'")
        return schemas_by_filename[ref], schemas_by_filename[ref]

    node: Any = target_root
    if pointer:
        for token in pointer.lstrip("/").split("/"):
            unescaped = token.replace("~1", "/").replace("~0", "~")
            if not isinstance(node, dict) or unescaped not in node:
                raise ValueError(f"Unresolved JSON pointer '{ref}'")
            node = node[unescaped]
    if not isinstance(node, dict):
        raise ValueError(f"$ref '{ref}' did not resolve to a schema object")
    return node, target_root


def validate_instance(
    instance: Any,
    schema: dict[str, Any],
    schemas_by_filename: dict[str, dict[str, Any]],
    path: str = "$",
    current_root: dict[str, Any] | None = None,
    _depth: int = 0,
) -> list[str]:
    """Validates a decoded JSON instance against a JSON Schema Draft 2020-12 subset."""
    if _depth > 64:
        return [f"{path}: exceeded maximum schema recursion depth"]
    root_schema = current_root if current_root is not None else schema
    errors: list[str] = []

    if "$ref" in schema:
        ref = schema["$ref"]
        try:
            target, target_root = _resolve_ref(ref, schemas_by_filename, root_schema)
        except ValueError as exc:
            return [f"{path}: {exc}"]
        errors.extend(
            validate_instance(instance, target, schemas_by_filename, path, target_root, _depth + 1)
        )

    if "anyOf" in schema:
        branches = schema["anyOf"]
        branch_errors: list[list[str]] = []
        matched = False
        for branch in branches:
            b_errs = validate_instance(instance, branch, schemas_by_filename, path, root_schema, _depth + 1)
            if not b_errs:
                matched = True
                break
            branch_errors.append(b_errs)
        if not matched:
            joined = "; ".join(errs[0] for errs in branch_errors if errs)
            errors.append(f"{path}: value did not match anyOf branches ({joined})")

    if "allOf" in schema:
        for sub in schema["allOf"]:
            errors.extend(
                validate_instance(instance, sub, schemas_by_filename, path, root_schema, _depth + 1)
            )

    if "type" in schema:
        expected_types = schema["type"]
        if isinstance(expected_types, str):
            expected_list = [expected_types]
        else:
            expected_list = list(expected_types)
        if not any(_matches_json_type(instance, t) for t in expected_list):
            errors.append(
                f"{path}: expected type {expected_types}, got {type(instance).__name__} ({instance!r})"
            )
            return errors

    if "enum" in schema:
        allowed = schema["enum"]
        if not any(_enum_equals(instance, candidate) for candidate in allowed):
            errors.append(f"{path}: value {instance!r} is not in enum {allowed!r}")

    if isinstance(instance, (int, float)) and not isinstance(instance, bool):
        if not math.isfinite(instance):
            errors.append(f"{path}: numeric value must be finite, got {instance!r}")
        else:
            if "minimum" in schema and instance < schema["minimum"]:
                errors.append(f"{path}: value {instance} < minimum {schema['minimum']}")
            if "maximum" in schema and instance > schema["maximum"]:
                errors.append(f"{path}: value {instance} > maximum {schema['maximum']}")
            if "exclusiveMinimum" in schema and not (instance > schema["exclusiveMinimum"]):
                errors.append(f"{path}: value {instance} <= exclusiveMinimum {schema['exclusiveMinimum']}")
            if "exclusiveMaximum" in schema and not (instance < schema["exclusiveMaximum"]):
                errors.append(f"{path}: value {instance} >= exclusiveMaximum {schema['exclusiveMaximum']}")

    if isinstance(instance, str):
        if "minLength" in schema and len(instance) < schema["minLength"]:
            errors.append(f"{path}: string length {len(instance)} < minLength {schema['minLength']}")
        if "maxLength" in schema and len(instance) > schema["maxLength"]:
            errors.append(f"{path}: string length {len(instance)} > maxLength {schema['maxLength']}")

    if isinstance(instance, list):
        if "minItems" in schema and len(instance) < schema["minItems"]:
            errors.append(f"{path}: array length {len(instance)} < minItems {schema['minItems']}")
        if "maxItems" in schema and len(instance) > schema["maxItems"]:
            errors.append(f"{path}: array length {len(instance)} > maxItems {schema['maxItems']}")
        if "items" in schema and isinstance(schema["items"], dict):
            item_schema = schema["items"]
            for idx, item in enumerate(instance):
                errors.extend(
                    validate_instance(
                        item,
                        item_schema,
                        schemas_by_filename,
                        f"{path}[{idx}]",
                        root_schema,
                        _depth + 1,
                    )
                )

    if isinstance(instance, dict):
        props = schema.get("properties", {})
        for req_key in schema.get("required", []):
            if req_key not in instance:
                errors.append(f"{path}: missing required property '{req_key}'")

        additional = schema.get("additionalProperties", True)
        for key, val in instance.items():
            if key in props:
                errors.extend(
                    validate_instance(
                        val,
                        props[key],
                        schemas_by_filename,
                        f"{path}.{key}",
                        root_schema,
                        _depth + 1,
                    )
                )
            elif additional is False:
                errors.append(f"{path}: unexpected additional property '{key}'")
            elif isinstance(additional, dict):
                errors.extend(
                    validate_instance(
                        val,
                        additional,
                        schemas_by_filename,
                        f"{path}.{key}",
                        root_schema,
                        _depth + 1,
                    )
                )

    return errors


# ---------------------------------------------------------------------------
# Hygiene & Parity Checks
# ---------------------------------------------------------------------------


def check_signal_engine_imports() -> list[str]:
    errors: list[str] = []
    sources_dir = ROOT / "Packages" / "SignalEngine" / "Sources"
    import_re = re.compile(
        r"^\s*(?:@(?:_exported|preconcurrency|testable|_implementationOnly|_weakLinked|_spi\([^)]*\))\s+)*"
        r"(?:(?:public|internal|package|fileprivate|private)\s+)?import\s+"
        r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z0-9_]+)"
    )
    for swift_file in sorted(sources_dir.rglob("*.swift")):
        text = swift_file.read_text(encoding="utf-8")
        for line_no, line in enumerate(text.splitlines(), start=1):
            m = import_re.match(line)
            if m and m.group(1) in FORBIDDEN_SIGNAL_ENGINE_IMPORTS:
                errors.append(
                    f"{swift_file.relative_to(ROOT)}:{line_no}: forbidden UI/framework import '{m.group(1)}' in SignalEngine"
                )
    return errors


def _navigate_schema(schema: dict[str, Any], path: tuple[str, ...]) -> dict[str, Any]:
    node: Any = schema
    for key in path:
        if not isinstance(node, dict) or key not in node:
            raise KeyError(f"Missing schema path {'.'.join(path)}")
        node = node[key]
    if not isinstance(node, dict):
        raise KeyError(f"Schema path {'.'.join(path)} is not an object")
    return node


def _schema_allows_null(prop_schema: dict[str, Any]) -> bool:
    t = prop_schema.get("type")
    if t == "null" or (isinstance(t, list) and "null" in t):
        return True
    if "anyOf" in prop_schema:
        return any(
            branch.get("type") == "null"
            or (isinstance(branch.get("type"), list) and "null" in branch["type"])
            for branch in prop_schema["anyOf"]
            if isinstance(branch, dict)
        )
    return False


def _audit_schema_structure_recursive(
    node: Any,
    schema_name: str,
    schemas_by_filename: dict[str, dict[str, Any]],
    path: str = "$",
) -> list[str]:
    """Recursively verifies `additionalProperties: false` on every object schema and `$ref` target integrity."""
    errors: list[str] = []
    if not isinstance(node, dict):
        return errors

    if "$ref" in node:
        ref = node["$ref"]
        try:
            _resolve_ref(ref, schemas_by_filename, schemas_by_filename[schema_name])
        except ValueError as exc:
            errors.append(f"{schema_name} ({path}): {exc}")

    node_type = node.get("type")
    is_object_schema = (
        node_type == "object"
        or (isinstance(node_type, list) and "object" in node_type)
        or "properties" in node
    )
    if is_object_schema and node.get("additionalProperties") is not False:
        errors.append(f"{schema_name} ({path}): object schema missing '\"additionalProperties\": false'")

    if "properties" in node and isinstance(node["properties"], dict):
        for prop_name, prop_schema in node["properties"].items():
            errors.extend(
                _audit_schema_structure_recursive(
                    prop_schema, schema_name, schemas_by_filename, f"{path}.properties.{prop_name}"
                )
            )
    if "items" in node and isinstance(node["items"], dict):
        errors.extend(
            _audit_schema_structure_recursive(
                node["items"], schema_name, schemas_by_filename, f"{path}.items"
            )
        )
    for combiner in ("anyOf", "oneOf", "allOf"):
        if combiner in node and isinstance(node[combiner], list):
            for idx, sub in enumerate(node[combiner]):
                errors.extend(
                    _audit_schema_structure_recursive(
                        sub, schema_name, schemas_by_filename, f"{path}.{combiner}[{idx}]"
                    )
                )
    return errors


def load_all_schemas() -> tuple[dict[str, dict[str, Any]], list[str]]:
    schemas: dict[str, dict[str, Any]] = {}
    errors: list[str] = []
    for filename in SCHEMA_FILES:
        path = SCHEMAS_DIR / filename
        if not path.is_file():
            errors.append(f"Missing required schema file Specs/schemas/{filename}")
            continue
        try:
            schemas[filename] = json.loads(path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"Invalid JSON in Specs/schemas/{filename}: {exc}")
    return schemas, errors


def check_all_schemas_swift_parity(schemas: dict[str, dict[str, Any]]) -> list[str]:
    errors: list[str] = []

    # 1. Recursive additionalProperties: false & $ref integrity across all 4 schemas
    for filename, schema in schemas.items():
        errors.extend(_audit_schema_structure_recursive(schema, filename, schemas))

    # Verify explicit cross-schema $ref links in signal.schema.json
    if "signal.schema.json" in schemas:
        sig_props = schemas["signal.schema.json"].get("properties", {})
        if sig_props.get("recentCandles", {}).get("items", {}).get("$ref") != "candle.schema.json":
            errors.append("signal.schema.json: recentCandles.items must $ref 'candle.schema.json'")
        ai_any_of = sig_props.get("aiJudgment", {}).get("anyOf", [])
        if not any(isinstance(b, dict) and b.get("$ref") == "reflex_judgment.schema.json" for b in ai_any_of):
            errors.append("signal.schema.json: aiJudgment.anyOf must $ref 'reflex_judgment.schema.json'")
        if not any(isinstance(b, dict) and b.get("type") == "null" for b in ai_any_of):
            errors.append("signal.schema.json: aiJudgment.anyOf must allow 'null'")

    # 2. Exact 1:1 Swift struct CodingKeys / stored property & required/optional parity for ALL 17 structs
    struct_bindings: tuple[tuple[str, tuple[str, ...], str, str], ...] = (
        ("candle.schema.json", (), "Models/Candle.swift", "Candle"),
        ("economic_event.schema.json", (), "Models/MacroModels.swift", "EconomicEvent"),
        ("reflex_judgment.schema.json", (), "Models/SignalModels.swift", "ReflexJudgment"),
        ("signal.schema.json", (), "Models/SignalModels.swift", "TradeSignal"),
        ("signal.schema.json", ("properties", "levels"), "Models/SignalModels.swift", "TradeLevels"),
        ("signal.schema.json", ("properties", "alignedStrategies", "items"), "Models/SignalModels.swift", "StrategyContribution"),
        ("signal.schema.json", ("properties", "psychologyReport"), "Models/PsychologyModels.swift", "PsychologyReport"),
        ("signal.schema.json", ("properties", "psychologyReport", "properties", "evidence", "items"), "Models/PsychologyModels.swift", "BehavioralEvidence"),
        ("signal.schema.json", ("properties", "overlays"), "Models/SignalModels.swift", "ChartOverlayData"),
        ("signal.schema.json", ("properties", "overlays", "properties", "zones", "items"), "Models/SignalModels.swift", "PriceZoneOverlay"),
        ("signal.schema.json", ("properties", "overlays", "properties", "traps", "items"), "Models/TrapModels.swift", "BehavioralTrap"),
        ("signal.schema.json", ("properties", "overlays", "properties", "structureEvents", "items"), "Models/ChartSignalOverlayModel.swift", "StructureOverlayEvent"),
        ("signal.schema.json", ("properties", "strengthBreakdown"), "Models/SignalModels.swift", "SignalStrengthBreakdown"),
        ("signal.schema.json", ("properties", "strengthBreakdown", "properties", "moduleContributions", "items"), "Models/SignalModels.swift", "StrategyModuleWeightEntry"),
        ("signal.schema.json", ("properties", "strengthBreakdown", "properties", "gateMargins", "items"), "Models/SignalModels.swift", "GateMarginItem"),
        ("signal.schema.json", ("properties", "orderFlowSummary"), "Models/ChartSignalOverlayModel.swift", "ChartOrderFlowSummary"),
        ("signal.schema.json", ("properties", "narrative"), "Narrative/SignalNarrativeBuilder.swift", "SignalNarrative"),
    )

    for schema_file, schema_path, swift_rel, struct_name in struct_bindings:
        if schema_file not in schemas:
            continue
        swift_file = SIGNAL_ENGINE_SOURCES / swift_rel
        try:
            swift_all, swift_non_opt, swift_opt, parse_errs = parse_swift_struct_schema_fields(swift_file, struct_name)
        except Exception as exc:
            errors.append(f"Failed parsing Swift struct {struct_name} ({swift_rel}): {exc}")
            continue
        errors.extend(parse_errs)

        try:
            node = _navigate_schema(schemas[schema_file], schema_path)
        except KeyError as exc:
            errors.append(f"{schema_file}: {exc} (for Swift struct {struct_name})")
            continue

        schema_props = node.get("properties", {})
        schema_keys = set(schema_props.keys())
        swift_key_set = set(swift_all)
        loc = f"{schema_file}:{'.'.join(schema_path) or '$'} <-> {struct_name}"

        missing_in_schema = sorted(swift_key_set - schema_keys)
        extra_in_schema = sorted(schema_keys - swift_key_set)
        if missing_in_schema:
            errors.append(f"{loc}: Swift properties missing from JSON schema: {missing_in_schema}")
        if extra_in_schema:
            errors.append(f"{loc}: JSON schema properties not in Swift struct: {extra_in_schema}")

        schema_required = set(node.get("required", []))
        expected_required = set(swift_non_opt)
        missing_req = sorted(expected_required - schema_required)
        unexpected_req = sorted(schema_required - expected_required)
        if missing_req:
            errors.append(f"{loc}: non-optional Swift properties missing from schema 'required': {missing_req}")
        if unexpected_req:
            errors.append(f"{loc}: optional/unknown properties listed in schema 'required': {unexpected_req}")

        for opt_key in swift_opt:
            if opt_key in schema_props and not _schema_allows_null(schema_props[opt_key]):
                errors.append(f"{loc}: optional Swift property '{opt_key}' must allow null in JSON schema")
        for req_key in swift_non_opt:
            if req_key in schema_props and _schema_allows_null(schema_props[req_key]):
                errors.append(f"{loc}: non-optional Swift property '{req_key}' must not allow null in JSON schema")

    # 3. Exact raw-value parity for ALL 21 top-level enums + 2 nested enums across all 4 schemas
    enum_bindings: tuple[tuple[str, tuple[str, ...], str, tuple[str, ...], bool, tuple[str, ...]], ...] = (
        # (swift_rel, swift_type_path, schema_file, schema_prop_path, nullable, extra_values)
        ("Models/MarketTypes.swift", ("MarketClass",), "signal.schema.json", ("properties", "marketClass"), False, ()),
        ("Models/MarketTypes.swift", ("Timeframe",), "signal.schema.json", ("properties", "timeframe"), False, ()),
        ("Models/MarketTypes.swift", ("Timeframe",), "signal.schema.json", ("properties", "htfTimeframe"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "reflex_judgment.schema.json", ("properties", "direction"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "direction"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "htfBias"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "alignedStrategies", "items", "properties", "direction"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "psychologyReport", "properties", "proDirection"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "psychologyReport", "properties", "retailCrowdDirection"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "psychologyReport", "properties", "macroPositioningDirection"), True, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "psychologyReport", "properties", "evidence", "items", "properties", "proBias"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "psychologyReport", "properties", "evidence", "items", "properties", "retailBias"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "overlays", "properties", "zones", "items", "properties", "direction"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "overlays", "properties", "structureEvents", "items", "properties", "direction"), False, ()),
        ("Models/MarketTypes.swift", ("TradeDirection",), "signal.schema.json", ("properties", "orderFlowSummary", "properties", "liquidationExhaustionDirectionRaw"), True, ()),
        ("Models/MarketTypes.swift", ("SignalCategory",), "signal.schema.json", ("properties", "category"), False, ()),
        ("Models/MarketTypes.swift", ("SignalCategory",), "signal.schema.json", ("properties", "psychologyReport", "properties", "signalCategory"), False, ()),
        ("Models/MarketTypes.swift", ("SignalTier",), "signal.schema.json", ("properties", "tier"), False, ()),
        ("Models/MarketTypes.swift", ("MarketRegime",), "signal.schema.json", ("properties", "regime"), False, ()),
        ("Models/MarketTypes.swift", ("RiskState",), "reflex_judgment.schema.json", ("properties", "risk_state"), False, ()),
        ("Models/MarketTypes.swift", ("RiskState",), "signal.schema.json", ("properties", "riskState"), False, ()),
        ("Models/MarketTypes.swift", ("KillzoneSession",), "signal.schema.json", ("properties", "killzone"), False, ()),
        ("Models/MarketTypes.swift", ("StrategyGroup",), "signal.schema.json", ("properties", "alignedStrategies", "items", "properties", "group"), False, ()),
        ("Models/TrapModels.swift", ("TrapDirection",), "signal.schema.json", ("properties", "trapDirection"), True, ()),
        ("Models/TrapModels.swift", ("TrapDirection",), "signal.schema.json", ("properties", "overlays", "properties", "traps", "items", "properties", "direction"), False, ()),
        ("Models/TrapModels.swift", ("TrapLifecycleState",), "signal.schema.json", ("properties", "overlays", "properties", "traps", "items", "properties", "state"), False, ()),
        ("Models/TrapModels.swift", ("TrapTriggerKind",), "signal.schema.json", ("properties", "overlays", "properties", "traps", "items", "properties", "triggerKind"), False, ()),
        ("Models/SignalModels.swift", ("SignalOrigin",), "signal.schema.json", ("properties", "origin"), False, ()),
        ("Models/StrategyID.swift", ("StrategyID",), "signal.schema.json", ("properties", "matchedStrategyIDs", "items"), False, ()),
        ("Models/MacroModels.swift", ("CalendarSource",), "economic_event.schema.json", ("properties", "source"), False, ()),
        ("Models/MacroModels.swift", ("CanonicalMacroIndicator",), "economic_event.schema.json", ("properties", "canonicalIndicator"), True, ()),
        ("Models/MacroModels.swift", ("MacroImportance",), "economic_event.schema.json", ("properties", "importance"), False, ()),
        ("Models/MacroModels.swift", ("CalendarTimeMode",), "economic_event.schema.json", ("properties", "timeMode"), False, ()),
        ("OrderFlow/OrderFlowAnalyzer.swift", ("OrderFlowAlignment",), "signal.schema.json", ("properties", "orderFlowSummary", "properties", "alignment"), False, ()),
        ("OrderFlow/OrderFlowAnalyzer.swift", ("OrderFlowAlignment",), "signal.schema.json", ("properties", "orderFlowStatus"), False, ("off", "non_crypto")),
        ("OrderFlow/OrderFlowAnalyzer.swift", ("OrderFlowAlignment",), "signal.schema.json", ("properties", "strengthBreakdown", "properties", "orderFlowStatus"), True, ("off", "non_crypto")),
        ("OrderFlow/OrderFlowAnalyzer.swift", ("OrderFlowDivergence",), "signal.schema.json", ("properties", "orderFlowSummary", "properties", "divergenceRaw"), True, ()),
        ("OrderFlow/OrderFlowAnalyzer.swift", ("OrderFlowAbsorptionState",), "signal.schema.json", ("properties", "orderFlowSummary", "properties", "absorptionRaw"), True, ()),
        ("Models/SignalModels.swift", ("PriceZoneOverlay", "ZoneKind"), "signal.schema.json", ("properties", "overlays", "properties", "zones", "items", "properties", "kind"), False, ()),
        ("Models/ChartSignalOverlayModel.swift", ("StructureOverlayEvent", "Kind"), "signal.schema.json", ("properties", "overlays", "properties", "structureEvents", "items", "properties", "kind"), False, ()),
    )

    enum_cache: dict[tuple[str, tuple[str, ...]], list[str]] = {}
    for swift_rel, type_path, schema_file, schema_path, nullable, extra in enum_bindings:
        if schema_file not in schemas:
            continue
        cache_key = (swift_rel, type_path)
        if cache_key not in enum_cache:
            try:
                enum_cache[cache_key] = parse_swift_string_enum(SIGNAL_ENGINE_SOURCES / swift_rel, type_path)
            except Exception as exc:
                errors.append(f"Failed parsing Swift enum {'.'.join(type_path)} ({swift_rel}): {exc}")
                continue
        swift_values = enum_cache[cache_key]
        expected: list[Any] = list(swift_values)
        for val in extra:
            if val not in expected:
                expected.append(val)
        if nullable:
            expected.append(None)

        try:
            node = _navigate_schema(schemas[schema_file], schema_path)
        except KeyError as exc:
            errors.append(f"{schema_file}: {exc} (for Swift enum {'.'.join(type_path)})")
            continue

        actual = node.get("enum")
        if not isinstance(actual, list):
            errors.append(
                f"{schema_file}:{'.'.join(schema_path)} missing 'enum' for Swift {'.'.join(type_path)}"
            )
            continue

        # Order-insensitive set parity (preserving null distinction) + duplicate check
        if len(actual) != len(set(actual)):
            errors.append(f"{schema_file}:{'.'.join(schema_path)} contains duplicate enum entries: {actual}")
        if set(actual) != set(expected):
            errors.append(
                f"{schema_file}:{'.'.join(schema_path)} enum mismatch vs Swift {'.'.join(type_path)}: "
                f"expected {expected}, got {actual}"
            )

    # 4. ReflexJudgment.isSchemaValid() string-set parity (`validRegimes`, `validCatalysts`)
    if "reflex_judgment.schema.json" in schemas:
        rj_props = schemas["reflex_judgment.schema.json"].get("properties", {})
        signal_models_path = SIGNAL_ENGINE_SOURCES / "Models" / "SignalModels.swift"
        for swift_set_name, schema_key in (("validRegimes", "regime"), ("validCatalysts", "catalyst_bias")):
            try:
                swift_vals = _extract_swift_set_literals(signal_models_path, swift_set_name)
                schema_vals = rj_props.get(schema_key, {}).get("enum")
                if set(swift_vals) != set(schema_vals or []):
                    errors.append(
                        f"reflex_judgment.schema.json:{schema_key} enum mismatch vs ReflexJudgment.{swift_set_name}: "
                        f"expected {swift_vals}, got {schema_vals}"
                    )
            except Exception as exc:
                errors.append(str(exc))

    return errors


def check_caf_sound_wiring() -> list[str]:
    errors: list[str] = []
    project_yml = (ROOT / "project.yml").read_text(encoding="utf-8")
    sounds_dir = ROOT / "Confluence" / "Resources" / "Sounds"
    for caf in REQUIRED_CAF_FILES:
        if caf not in project_yml:
            errors.append(f"project.yml missing audio resource wiring for {caf}")
        if not (sounds_dir / caf).is_file():
            errors.append(f"Missing required audio asset Confluence/Resources/Sounds/{caf}")
    return errors


def check_dead_dependency_and_asset_hygiene() -> list[str]:
    errors: list[str] = []
    project_yml = (ROOT / "project.yml").read_text(encoding="utf-8")
    for pattern, description in FORBIDDEN_PROJECT_YML_PATTERNS:
        if pattern.search(project_yml):
            errors.append(f"project.yml re-introduces {description}")

    for rel_path in FORBIDDEN_REPO_ASSETS:
        if (ROOT / rel_path).exists():
            errors.append(f"Removed dead asset/script still present on disk: {rel_path}")

    info_plist_path = ROOT / "Confluence" / "Resources" / "Info.plist"
    if not info_plist_path.is_file():
        errors.append("Missing Confluence/Resources/Info.plist")
    else:
        plist_text = info_plist_path.read_text(encoding="utf-8")
        if SECRET_TOKEN_REGEX.search(plist_text) or HEX_SECRET_STRING_REGEX.search(plist_text):
            errors.append("Confluence/Resources/Info.plist contains forbidden secret or API-key-like token")

    return errors


def _match_fixture_schema(filename: str) -> tuple[str, str] | None:
    """Maps fixture filename to (category_key, schema_filename)."""
    stem = pathlib.Path(filename).stem
    for category, schema_file in (
        ("candle", "candle.schema.json"),
        ("economic_event", "economic_event.schema.json"),
        ("reflex_judgment", "reflex_judgment.schema.json"),
        ("signal", "signal.schema.json"),
    ):
        if stem == category or stem.startswith(f"{category}_"):
            return category, schema_file
    return None


def check_fixtures(
    fixtures_dir: pathlib.Path,
    schemas: dict[str, dict[str, Any]],
    require_fixtures: bool,
) -> tuple[list[str], int]:
    errors: list[str] = []
    if not fixtures_dir.is_dir():
        return [f"Fixtures directory does not exist: {fixtures_dir}"], 0

    fixture_files = sorted(p for p in fixtures_dir.iterdir() if p.is_file() and p.suffix == ".json")
    seen_categories: set[str] = set()
    validated_count = 0

    for fixture_path in fixture_files:
        mapping = _match_fixture_schema(fixture_path.name)
        if mapping is None:
            errors.append(
                f"Unrecognized fixture filename '{fixture_path.name}' in {fixtures_dir} "
                f"(expected candle*.json, economic_event*.json, reflex_judgment*.json, or signal*.json)"
            )
            continue
        category, schema_file = mapping
        seen_categories.add(category)

        try:
            payload = json.loads(fixture_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"Fixture '{fixture_path.name}' is not valid JSON: {exc}")
            continue

        schema = schemas.get(schema_file)
        if schema is None:
            errors.append(f"Cannot validate '{fixture_path.name}': schema '{schema_file}' failed to load")
            continue

        errs = validate_instance(payload, schema, schemas, path="$")
        for err in errs:
            errors.append(f"Fixture '{fixture_path.name}' vs {schema_file}: {err}")
        validated_count += 1

    if require_fixtures:
        required_categories = ("candle", "economic_event", "reflex_judgment", "signal")
        missing = [cat for cat in required_categories if cat not in seen_categories]
        if missing:
            errors.append(
                f"Missing required schema fixture categories in {fixtures_dir}: "
                + ", ".join(f"{cat}*.json" for cat in missing)
            )

    return errors, validated_count


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify Confluence SignalEngine imports, 1:1 Swift <-> JSON Schema parity, CI hygiene, and fixtures."
    )
    parser.add_argument(
        "--fixtures-dir",
        type=pathlib.Path,
        default=None,
        help="Optional directory of emitted JSON fixtures (candle*.json, economic_event*.json, reflex_judgment*.json, signal*.json) to validate.",
    )
    parser.add_argument(
        "--require-fixtures",
        action="store_true",
        help="Fail if any of the 4 schema fixture categories is missing from --fixtures-dir.",
    )
    args = parser.parse_args(argv)

    errors: list[str] = []
    errors.extend(check_signal_engine_imports())

    schemas, load_errors = load_all_schemas()
    errors.extend(load_errors)
    if not load_errors:
        errors.extend(check_all_schemas_swift_parity(schemas))

    errors.extend(check_caf_sound_wiring())
    errors.extend(check_dead_dependency_and_asset_hygiene())

    validated_fixtures = 0
    if args.require_fixtures and args.fixtures_dir is None:
        errors.append("--require-fixtures requires --fixtures-dir <path>")
    elif args.fixtures_dir is not None:
        fixture_errors, validated_fixtures = check_fixtures(args.fixtures_dir, schemas, args.require_fixtures)
        errors.extend(fixture_errors)

    if errors:
        print("CI Hygiene / Schema Parity Verification FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    fixture_note = f", {validated_fixtures} fixtures validated" if args.fixtures_dir is not None else ""
    print(
        "CI Hygiene & Schema Parity Verification PASSED "
        f"(Foundation-only SignalEngine, 17 structs & 23 enums across 4 schemas, .caf/asset/secret hygiene{fixture_note})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
