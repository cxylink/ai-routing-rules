#!/usr/bin/env python3
"""Build and validate AI routing rule files from a single domain source list.

Zero third-party dependencies are required; uses only Python standard library.
If PyYAML is installed, generated YAML is additionally verified via yaml.safe_load.
"""

from __future__ import annotations

import argparse
import importlib.util
import re
import sys
from pathlib import Path
from typing import Sequence

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SOURCE = REPO_ROOT / "rules" / "ai-domains.txt"
DEFAULT_YAML_OUT = REPO_ROOT / "rules" / "ai-services.yaml"
DEFAULT_LIST_OUT = REPO_ROOT / "rules" / "ai-services.list"

LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
TLD_ALPHA_RE = re.compile(r"^[a-z]{2,63}$")
TLD_PUNYCODE_RE = re.compile(r"^xn--[a-z0-9-]{2,59}$")
IPV4_RE = re.compile(r"^\d{1,3}(?:\.\d{1,3}){3}$")
YAML_ITEM_RE = re.compile(r"^  - DOMAIN-SUFFIX,([a-z0-9.-]+)$")
LIST_ITEM_RE = re.compile(r"^DOMAIN-SUFFIX,([a-z0-9.-]+)$")

Section = tuple[str, list[str]]


class RuleValidationError(ValueError):
    """Raised when domain source or generated rule files fail validation."""


def is_valid_domain(domain: str) -> bool:
    """Return True if domain is a normalized, lowercase, public-style hostname."""
    if not domain or domain != domain.strip() or domain != domain.lower():
        return False
    if any(ch.isspace() for ch in domain):
        return False
    if "://" in domain or "/" in domain or ":" in domain or "*" in domain:
        return False
    if domain.startswith(".") or domain.endswith(".") or ".." in domain:
        return False
    if len(domain) > 253 or IPV4_RE.fullmatch(domain):
        return False

    labels = domain.split(".")
    if len(labels) < 2:
        return False
    if not all(LABEL_RE.fullmatch(label) for label in labels):
        return False

    tld = labels[-1]
    return bool(TLD_ALPHA_RE.fullmatch(tld) or TLD_PUNYCODE_RE.fullmatch(tld))


def check_parent_child_overlap(domains: Sequence[str]) -> list[tuple[str, str]]:
    """Return sorted list of (parent, child) pairs where child is covered by parent."""
    domain_set = set(domains)
    overlaps: list[tuple[str, str]] = []
    for domain in sorted(domain_set):
        parts = domain.split(".")
        for idx in range(1, len(parts) - 1):
            parent = ".".join(parts[idx:])
            if parent in domain_set:
                overlaps.append((parent, domain))
    return overlaps


def parse_domains_file(path: Path, *, require_sorted: bool = False) -> list[Section]:
    """Parse categorized domains from rules/ai-domains.txt and validate integrity."""
    raw = path.read_bytes()
    if b"\r" in raw:
        raise RuleValidationError(f"{path}: contains CR line endings; LF is required.")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise RuleValidationError(f"{path}: invalid UTF-8 encoding: {exc}") from exc

    sections: list[Section] = []
    current_title: str | None = None
    current_domains: list[str] = []
    seen: dict[str, int] = {}

    for line_no, raw_line in enumerate(text.splitlines(), start=1):
        stripped = raw_line.strip()
        if not stripped:
            continue
        if stripped.startswith("#"):
            title = stripped.lstrip("#").strip()
            if not title:
                continue
            if current_title is not None and current_domains:
                sections.append((current_title, current_domains))
            current_title = title
            current_domains = []
            continue

        if raw_line != stripped:
            raise RuleValidationError(
                f"{path}:{line_no}: unexpected leading or trailing whitespace in '{raw_line}'."
            )
        if not is_valid_domain(stripped):
            raise RuleValidationError(f"{path}:{line_no}: invalid domain '{stripped}'.")
        if stripped in seen:
            raise RuleValidationError(
                f"{path}:{line_no}: duplicate domain '{stripped}' (first seen on line {seen[stripped]})."
            )
        seen[stripped] = line_no
        if current_title is None:
            current_title = "General AI Services"
        current_domains.append(stripped)

    if current_title is not None and current_domains:
        sections.append((current_title, current_domains))

    if not sections:
        raise RuleValidationError(f"{path}: no domains found.")

    all_domains = [domain for _, items in sections for domain in items]
    overlaps = check_parent_child_overlap(all_domains)
    if overlaps:
        pairs = ", ".join(f"{parent} covers {child}" for parent, child in overlaps)
        raise RuleValidationError(f"{path}: parent/child domain overlap detected: {pairs}.")

    normalized: list[Section] = []
    for title, items in sections:
        sorted_items = sorted(items)
        if require_sorted and items != sorted_items:
            raise RuleValidationError(
                f"{path}: section '{title}' is not sorted alphabetically."
            )
        normalized.append((title, sorted_items))

    return normalized


def render_yaml(sections: Sequence[Section]) -> str:
    """Render Mihomo / Clash Meta classical rule-provider YAML payload."""
    total = sum(len(items) for _, items in sections)
    lines = [
        "# Generated from rules/ai-domains.txt by scripts/build_and_validate_rules.py",
        "# Do not edit directly; update rules/ai-domains.txt and rerun the builder.",
        f"# Total domains: {total}",
        "payload:",
    ]
    for title, items in sections:
        lines.append(f"  # {title}")
        for domain in items:
            lines.append(f"  - DOMAIN-SUFFIX,{domain}")
    return "\n".join(lines) + "\n"


def render_list(sections: Sequence[Section]) -> str:
    """Render Shadowrocket / Surge / Quantumult X compatible DOMAIN-SUFFIX list."""
    total = sum(len(items) for _, items in sections)
    lines = [
        "# Generated from rules/ai-domains.txt by scripts/build_and_validate_rules.py",
        "# Do not edit directly; update rules/ai-domains.txt and rerun the builder.",
        f"# Total domains: {total}",
    ]
    for title, items in sections:
        lines.append("")
        lines.append(f"# {title}")
        for domain in items:
            lines.append(f"DOMAIN-SUFFIX,{domain}")
    return "\n".join(lines) + "\n"


def validate_yaml_text(text: str) -> list[str]:
    """Validate generated Mihomo/Clash classical YAML payload and return domains."""
    if "\r" in text:
        raise RuleValidationError("YAML output contains CR characters; LF is required.")
    if "\t" in text:
        raise RuleValidationError("YAML output contains tab characters.")

    payload_count = 0
    in_payload = False
    domains: list[str] = []
    seen: set[str] = set()

    for line_no, line in enumerate(text.splitlines(), start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if line == "payload:":
            payload_count += 1
            in_payload = True
            continue
        if not in_payload:
            raise RuleValidationError(
                f"YAML line {line_no}: unexpected content before 'payload:': '{line}'."
            )
        match = YAML_ITEM_RE.fullmatch(line)
        if not match:
            raise RuleValidationError(
                f"YAML line {line_no}: invalid rule entry '{line}'."
            )
        domain = match.group(1)
        if not is_valid_domain(domain):
            raise RuleValidationError(f"YAML line {line_no}: invalid domain '{domain}'.")
        if domain in seen:
            raise RuleValidationError(
                f"YAML line {line_no}: duplicate domain '{domain}'."
            )
        seen.add(domain)
        domains.append(domain)

    if payload_count != 1:
        raise RuleValidationError(
            f"YAML output must contain exactly one top-level 'payload:' key (found {payload_count})."
        )
    if not domains:
        raise RuleValidationError("YAML payload is empty.")

    if importlib.util.find_spec("yaml") is not None:
        import yaml  # type: ignore[import-not-found]

        loaded = yaml.safe_load(text)
        if not isinstance(loaded, dict) or list(loaded.keys()) != ["payload"]:
            raise RuleValidationError("PyYAML check failed: unexpected top-level structure.")
        payload = loaded["payload"]
        if not isinstance(payload, list) or len(payload) != len(domains):
            raise RuleValidationError("PyYAML check failed: payload list mismatch.")

    return domains


def validate_list_text(text: str) -> list[str]:
    """Validate generated DOMAIN-SUFFIX list and return domains."""
    if "\r" in text:
        raise RuleValidationError("List output contains CR characters; LF is required.")

    domains: list[str] = []
    seen: set[str] = set()

    for line_no, line in enumerate(text.splitlines(), start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if line != stripped:
            raise RuleValidationError(
                f"List line {line_no}: unexpected leading or trailing whitespace."
            )
        match = LIST_ITEM_RE.fullmatch(line)
        if not match:
            raise RuleValidationError(
                f"List line {line_no}: invalid rule entry '{line}'."
            )
        domain = match.group(1)
        if not is_valid_domain(domain):
            raise RuleValidationError(f"List line {line_no}: invalid domain '{domain}'.")
        if domain in seen:
            raise RuleValidationError(
                f"List line {line_no}: duplicate domain '{domain}'."
            )
        seen.add(domain)
        domains.append(domain)

    if not domains:
        raise RuleValidationError("List output is empty.")

    return domains


def _read_utf8_lf(path: Path) -> str:
    if not path.is_file():
        raise RuleValidationError(f"Missing required rule artifact: {path}")
    raw = path.read_bytes()
    if b"\r" in raw:
        raise RuleValidationError(f"{path}: contains CR line endings; LF is required.")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise RuleValidationError(f"{path}: invalid UTF-8 encoding: {exc}") from exc


def build_or_check(
    source: Path = DEFAULT_SOURCE,
    yaml_out: Path = DEFAULT_YAML_OUT,
    list_out: Path = DEFAULT_LIST_OUT,
    *,
    check: bool = False,
) -> dict[str, object]:
    """Build or verify generated rule files from source and return summary stats."""
    sections = parse_domains_file(source, require_sorted=check)
    expected_yaml = render_yaml(sections)
    expected_list = render_list(sections)

    yaml_domains = validate_yaml_text(expected_yaml)
    list_domains = validate_list_text(expected_list)
    if yaml_domains != list_domains:
        raise RuleValidationError("Internal error: YAML and list outputs diverged.")

    if check:
        actual_yaml = _read_utf8_lf(yaml_out)
        actual_list = _read_utf8_lf(list_out)
        validate_yaml_text(actual_yaml)
        validate_list_text(actual_list)
        if actual_yaml != expected_yaml:
            raise RuleValidationError(
                f"{yaml_out} is out of sync with {source}. Run build_and_validate_rules.py."
            )
        if actual_list != expected_list:
            raise RuleValidationError(
                f"{list_out} is out of sync with {source}. Run build_and_validate_rules.py."
            )
    else:
        yaml_out.parent.mkdir(parents=True, exist_ok=True)
        list_out.parent.mkdir(parents=True, exist_ok=True)
        yaml_out.write_text(expected_yaml, encoding="utf-8", newline="\n")
        list_out.write_text(expected_list, encoding="utf-8", newline="\n")

    section_counts = {title: len(items) for title, items in sections}
    return {
        "total": len(yaml_domains),
        "sections": section_counts,
        "yaml_out": str(yaml_out),
        "list_out": str(list_out),
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Build and validate Mihomo YAML and Shadowrocket/Surge rule lists."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Validate source sorting and verify generated files are up to date.",
    )
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--yaml-out", type=Path, default=DEFAULT_YAML_OUT)
    parser.add_argument("--list-out", type=Path, default=DEFAULT_LIST_OUT)
    args = parser.parse_args(argv)

    try:
        summary = build_or_check(
            args.source, args.yaml_out, args.list_out, check=args.check
        )
    except RuleValidationError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    mode = "CHECK PASSED" if args.check else "BUILD PASSED"
    print(f"{mode}: {summary['total']} domains validated (0 duplicates, 0 overlaps, 0 invalid).")
    sections = summary["sections"]
    assert isinstance(sections, dict)
    for title, count in sections.items():
        print(f"  - {title}: {count}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
