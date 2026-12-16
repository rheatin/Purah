#!/usr/bin/env python3
"""
Purah-Market catalog.json PR CI validator (zero external dependencies).

Validates schemaVersion, plugin & theme required fields, sha256 format,
non-colliding / non-reserved IDs, HTTPS download URLs, allowedDomains /
allowedURLSchemes safety policies, and optional on-disk manifest integrity.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

RESERVED_BUILTIN_PLUGIN_IDS = {
    "vitals",
    "scripts",
    "terminal",
    "notes",
    "shelf",
    "music",
    "calendar",
    "todo",
    "clipboard",
    "ai",
}

RESERVED_BUILTIN_THEME_IDS = {
    "liquid-native",
    "sheikah-slate",
    "daylight-paper",
    "tactile-studio",
}

VALID_EDGES = {"left", "right"}
VALID_ZONES = {"glance", "goldenAction", "quickFlick"}
VALID_RUNTIMES = {"js", "swift"}
HARD_BLOCKED_SCHEMES = {
    "file",
    "javascript",
    "data",
    "vbscript",
    "blob",
    "about",
    "applescript",
    "osascript",
}
BLOCKED_HOSTS = {
    "localhost",
    "127.0.0.1",
    "0.0.0.0",
    "::1",
    "169.254.169.254",
    "metadata.google.internal",
}

SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
PLUGIN_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
DOMAIN_LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
SCHEME_RE = re.compile(r"^[a-z][a-z0-9+.-]*$")


def is_valid_plugin_id(value: str) -> bool:
    if not isinstance(value, str) or not value:
        return False
    if ".." in value or "/" in value or "\\" in value or value.startswith("."):
        return False
    return bool(PLUGIN_ID_RE.match(value))


def is_valid_https_url(raw: str) -> bool:
    if not isinstance(raw, str) or not raw.strip():
        return False
    parsed = urlparse(raw.strip())
    return parsed.scheme == "https" and bool(parsed.netloc) and parsed.username is None and parsed.password is None


def is_valid_domain_pattern(raw: str) -> bool:
    if not isinstance(raw, str):
        return False
    pattern = raw.strip().lower().rstrip(".")
    if not pattern or any(ch in pattern for ch in ("://", "/", "?", "#", "@", ":")) or any(ch.isspace() for ch in pattern):
        return False
    body = pattern[2:] if pattern.startswith("*.") else pattern
    if "*" in body or body in BLOCKED_HOSTS:
        return False
    labels = body.split(".")
    if len(labels) < 2:
        return False
    return all(bool(DOMAIN_LABEL_RE.match(label)) for label in labels)


def validate_manifest_directory(plugin_id: str, entry: dict[str, Any], manifest_dir: Path, errors: list[str]) -> None:
    manifest_path = manifest_dir / "manifest.json"
    if not manifest_path.is_file():
        errors.append(f"plugin '{plugin_id}': missing manifest.json at {manifest_path}")
        return
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except Exception as exc:
        errors.append(f"plugin '{plugin_id}': invalid manifest.json ({exc})")
        return

    if not isinstance(manifest, dict):
        errors.append(f"plugin '{plugin_id}': manifest.json root must be a JSON object")
        return

    if manifest.get("id") != plugin_id:
        errors.append(f"plugin '{plugin_id}': manifest.json id '{manifest.get('id')}' does not match catalog id")
    if entry.get("version") and manifest.get("version") != entry.get("version"):
        errors.append(
            f"plugin '{plugin_id}': manifest.json version '{manifest.get('version')}' does not match catalog version '{entry.get('version')}'"
        )

    runtime = (entry.get("runtime") or manifest.get("runtime") or "").lower()
    if runtime == "js":
        declared_entry = manifest.get("entry")
        candidates = [declared_entry] if isinstance(declared_entry, str) and declared_entry.strip() else ["main.js", "index.js"]
        canonical_root = manifest_dir.resolve()
        found = False
        for rel in candidates:
            rel_clean = rel.strip()
            if rel_clean.startswith(("/", "~")) or "\\" in rel_clean or "\x00" in rel_clean or ".." in Path(rel_clean).parts:
                errors.append(f"plugin '{plugin_id}': unsafe entry path '{rel_clean}' in manifest.json")
                return
            candidate = (canonical_root / rel_clean).resolve()
            try:
                candidate.relative_to(canonical_root)
            except ValueError:
                errors.append(f"plugin '{plugin_id}': entry path '{rel_clean}' escapes plugin directory")
                return
            if candidate.is_file():
                found = True
                break
        if not found:
            errors.append(f"plugin '{plugin_id}': JS entry script not found in {manifest_dir}")


def validate_plugin_entry(
    idx: int,
    entry: Any,
    seen_ids: set[str],
    strict: bool,
    plugins_dir: Path | None,
    errors: list[str],
) -> None:
    prefix = f"plugins[{idx}]"
    if not isinstance(entry, dict):
        errors.append(f"{prefix}: entry must be a JSON object")
        return

    plugin_id = entry.get("id")
    if not isinstance(plugin_id, str) or not is_valid_plugin_id(plugin_id):
        errors.append(f"{prefix}: invalid or missing 'id' ({plugin_id!r})")
        return

    label = f"plugins[{idx}] ('{plugin_id}')"
    if plugin_id in RESERVED_BUILTIN_PLUGIN_IDS:
        errors.append(f"{label}: collides with reserved built-in plugin id")
    if plugin_id in seen_ids:
        errors.append(f"{label}: duplicate plugin id")
    seen_ids.add(plugin_id)

    for req_str in ("displayName", "systemIcon", "author", "version", "description"):
        val = entry.get(req_str)
        if not isinstance(val, str) or not val.strip():
            errors.append(f"{label}: missing or empty required string '{req_str}'")

    if entry.get("defaultEdge") not in VALID_EDGES:
        errors.append(f"{label}: 'defaultEdge' must be one of {sorted(VALID_EDGES)}")
    if entry.get("preferredZone") not in VALID_ZONES:
        errors.append(f"{label}: 'preferredZone' must be one of {sorted(VALID_ZONES)}")

    weight = entry.get("ergonomicWeight")
    if not isinstance(weight, (int, float)) or isinstance(weight, bool) or weight <= 0:
        errors.append(f"{label}: 'ergonomicWeight' must be a positive number")

    ratio = entry.get("minLengthRatio")
    if not isinstance(ratio, (int, float)) or isinstance(ratio, bool) or not (0 < ratio <= 1.0):
        errors.append(f"{label}: 'minLengthRatio' must be a number in (0, 1]")

    color_hex = entry.get("defaultColorHex")
    if not isinstance(color_hex, str) or not HEX_COLOR_RE.match(color_hex):
        errors.append(f"{label}: 'defaultColorHex' must match #RRGGBB (got {color_hex!r})")

    download_url = entry.get("downloadUrl")
    if not is_valid_https_url(download_url):
        errors.append(f"{label}: 'downloadUrl' must be a valid https:// URL")

    sha256 = entry.get("sha256")
    if sha256 is None:
        if strict:
            errors.append(f"{label}: missing required 'sha256' in strict mode")
    elif not isinstance(sha256, str) or not SHA256_RE.match(sha256):
        errors.append(f"{label}: 'sha256' must be 64 lowercase hex characters")

    runtime = entry.get("runtime")
    if runtime is not None and (not isinstance(runtime, str) or runtime.lower() not in VALID_RUNTIMES):
        errors.append(f"{label}: 'runtime' must be one of {sorted(VALID_RUNTIMES)}")

    allowed_domains = entry.get("allowedDomains")
    if allowed_domains is not None:
        if not isinstance(allowed_domains, list) or not all(isinstance(d, str) for d in allowed_domains):
            errors.append(f"{label}: 'allowedDomains' must be a list of domain strings")
        else:
            for domain in allowed_domains:
                if not is_valid_domain_pattern(domain):
                    errors.append(f"{label}: invalid domain pattern in 'allowedDomains': {domain!r}")

    allowed_schemes = entry.get("allowedURLSchemes")
    if allowed_schemes is not None:
        if not isinstance(allowed_schemes, list) or not all(isinstance(s, str) for s in allowed_schemes):
            errors.append(f"{label}: 'allowedURLSchemes' must be a list of URL scheme strings")
        else:
            for scheme in allowed_schemes:
                clean = scheme.strip().lower()
                if clean in HARD_BLOCKED_SCHEMES:
                    errors.append(f"{label}: forbidden URL scheme in 'allowedURLSchemes': {scheme!r}")
                elif not SCHEME_RE.match(clean):
                    errors.append(f"{label}: malformed URL scheme in 'allowedURLSchemes': {scheme!r}")

    if plugins_dir is not None:
        candidate_dirs = [plugins_dir / plugin_id]
        short_name = plugin_id.split(".")[-1]
        if short_name != plugin_id:
            candidate_dirs.append(plugins_dir / short_name)
        matched = next((d for d in candidate_dirs if d.is_dir()), None)
        if matched is not None:
            validate_manifest_directory(plugin_id, entry, matched, errors)
        elif strict:
            errors.append(f"{label}: no matching plugin directory found under {plugins_dir}")


def validate_theme_entry(idx: int, entry: Any, seen_ids: set[str], strict: bool, errors: list[str]) -> None:
    prefix = f"themes[{idx}]"
    if not isinstance(entry, dict):
        errors.append(f"{prefix}: theme entry must be a JSON object")
        return

    theme_id = entry.get("id")
    if not isinstance(theme_id, str) or not is_valid_plugin_id(theme_id):
        errors.append(f"{prefix}: invalid or missing theme 'id' ({theme_id!r})")
        return

    label = f"themes[{idx}] ('{theme_id}')"
    if theme_id in RESERVED_BUILTIN_THEME_IDS:
        errors.append(f"{label}: collides with reserved built-in theme id")
    if theme_id in seen_ids:
        errors.append(f"{label}: duplicate theme id")
    seen_ids.add(theme_id)

    if not isinstance(entry.get("name"), str) or not entry["name"].strip():
        errors.append(f"{label}: missing or empty 'name'")

    download_url = entry.get("downloadUrl")
    if not is_valid_https_url(download_url):
        errors.append(f"{label}: 'downloadUrl' must be a valid https:// URL")

    sha256 = entry.get("sha256")
    if sha256 is None:
        if strict:
            errors.append(f"{label}: missing required 'sha256' in strict mode")
    elif not isinstance(sha256, str) or not SHA256_RE.match(sha256):
        errors.append(f"{label}: 'sha256' must be 64 lowercase hex characters")


def validate_catalog(
    catalog_path: Path,
    plugins_dir: Path | None = None,
    strict: bool = False,
) -> tuple[list[str], int, int]:
    errors: list[str] = []
    if not catalog_path.is_file():
        return [f"Catalog file not found: {catalog_path}"], 0, 0

    try:
        data = json.loads(catalog_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return [f"Failed to parse JSON in {catalog_path}: {exc}"], 0, 0

    if not isinstance(data, dict):
        return ["Catalog root must be a JSON object."], 0, 0

    schema_version = data.get("schemaVersion")
    if not isinstance(schema_version, int) or isinstance(schema_version, bool) or schema_version < 1:
        errors.append("'schemaVersion' must be a positive integer.")

    plugins = data.get("plugins")
    if not isinstance(plugins, list):
        errors.append("'plugins' must be a JSON array.")
        plugins = []

    themes = data.get("themes", [])
    if not isinstance(themes, list):
        errors.append("'themes' must be a JSON array when present.")
        themes = []

    seen_plugin_ids: set[str] = set()
    for idx, entry in enumerate(plugins):
        validate_plugin_entry(idx, entry, seen_plugin_ids, strict, plugins_dir, errors)

    seen_theme_ids: set[str] = set()
    for idx, entry in enumerate(themes):
        validate_theme_entry(idx, entry, seen_theme_ids, strict, errors)

    return errors, len(plugins), len(themes)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate a Purah-Market catalog.json file and optional local plugin manifests."
    )
    parser.add_argument(
        "catalog",
        nargs="?",
        default="catalog.json",
        help="Path to catalog.json (default: ./catalog.json)",
    )
    parser.add_argument(
        "--plugins-dir",
        type=Path,
        default=None,
        help="Optional directory containing plugin subfolders to cross-check manifest.json integrity.",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Require sha256 on every entry and require every catalog plugin to exist in --plugins-dir when provided.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    catalog_path = Path(args.catalog)
    errors, plugin_count, theme_count = validate_catalog(
        catalog_path=catalog_path,
        plugins_dir=args.plugins_dir,
        strict=args.strict,
    )
    if errors:
        print(f"Validation FAILED for {catalog_path} ({len(errors)} error(s)):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(f"Validation PASSED for {catalog_path} ({plugin_count} plugin(s), {theme_count} theme(s)).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
