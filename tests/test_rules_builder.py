"""Unit tests for scripts/build_and_validate_rules.py."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import build_and_validate_rules as builder  # noqa: E402


class RulesBuilderTest(unittest.TestCase):
    def test_valid_build_and_check_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "ai-domains.txt"
            yaml_out = root / "ai-services.yaml"
            list_out = root / "ai-services.list"
            source.write_text(
                "# OpenAI\nchatgpt.com\nopenai.com\n\n# Anthropic\nclaude.ai\n",
                encoding="utf-8",
                newline="\n",
            )

            summary = builder.build_or_check(source, yaml_out, list_out, check=False)
            self.assertEqual(summary["total"], 3)
            self.assertTrue(yaml_out.is_file())
            self.assertTrue(list_out.is_file())

            check_summary = builder.build_or_check(source, yaml_out, list_out, check=True)
            self.assertEqual(check_summary["total"], 3)
            self.assertNotIn(b"\r", yaml_out.read_bytes())
            self.assertNotIn(b"\r", list_out.read_bytes())

    def test_rejects_duplicate_domains(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "ai-domains.txt"
            source.write_text(
                "# A\nopenai.com\n# B\nopenai.com\n", encoding="utf-8", newline="\n"
            )
            with self.assertRaises(builder.RuleValidationError) as ctx:
                builder.parse_domains_file(source)
            self.assertIn("duplicate domain", str(ctx.exception))

    def test_rejects_parent_child_overlap(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "ai-domains.txt"
            source.write_text(
                "# OpenAI\napi.openai.com\nopenai.com\n", encoding="utf-8", newline="\n"
            )
            with self.assertRaises(builder.RuleValidationError) as ctx:
                builder.parse_domains_file(source)
            self.assertIn("overlap", str(ctx.exception))

    def test_rejects_invalid_domains(self) -> None:
        bad_domains = [
            "",
            "OpenAI.com",
            "https://openai.com",
            "openai.com/api",
            "*.openai.com",
            "openai..com",
            ".openai.com",
            "openai.com.",
            "openai.com:443",
            "bad domain.com",
            "localhost",
            "127.0.0.1",
            "example.123",
        ]
        for bad in bad_domains:
            with self.subTest(domain=bad):
                self.assertFalse(builder.is_valid_domain(bad))

    def test_rejects_malformed_yaml_and_list(self) -> None:
        bad_yamls = [
            "payload:\n\t- DOMAIN-SUFFIX,openai.com\n",
            "rules:\n  - DOMAIN-SUFFIX,openai.com\n",
            "payload:\n  - DOMAIN,openai.com\n",
            "payload:\n  - DOMAIN-SUFFIX,openai.com\npayload:\n  - DOMAIN-SUFFIX,claude.ai\n",
            "payload:\n",
        ]
        for sample in bad_yamls:
            with self.subTest(yaml=sample):
                with self.assertRaises(builder.RuleValidationError):
                    builder.validate_yaml_text(sample)

        bad_lists = [
            "DOMAIN,openai.com\n",
            "DOMAIN-SUFFIX,openai.com\r\n",
            "  DOMAIN-SUFFIX,openai.com\n",
            "DOMAIN-SUFFIX,openai.com\nDOMAIN-SUFFIX,openai.com\n",
            "# comment only\n",
        ]
        for sample in bad_lists:
            with self.subTest(list_text=sample):
                with self.assertRaises(builder.RuleValidationError):
                    builder.validate_list_text(sample)

    def test_check_fails_when_outputs_stale(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "ai-domains.txt"
            yaml_out = root / "ai-services.yaml"
            list_out = root / "ai-services.list"
            source.write_text("# A\nopenai.com\n", encoding="utf-8", newline="\n")
            builder.build_or_check(source, yaml_out, list_out, check=False)

            source.write_text(
                "# A\nclaude.ai\nopenai.com\n", encoding="utf-8", newline="\n"
            )
            with self.assertRaises(builder.RuleValidationError) as ctx:
                builder.build_or_check(source, yaml_out, list_out, check=True)
            self.assertIn("out of sync", str(ctx.exception))

    def test_repository_rules_are_valid_and_in_sync(self) -> None:
        summary = builder.build_or_check(
            builder.DEFAULT_SOURCE,
            builder.DEFAULT_YAML_OUT,
            builder.DEFAULT_LIST_OUT,
            check=True,
        )
        self.assertGreaterEqual(summary["total"], 70)
        for path in (
            builder.DEFAULT_SOURCE,
            builder.DEFAULT_YAML_OUT,
            builder.DEFAULT_LIST_OUT,
        ):
            self.assertNotIn(b"\r", path.read_bytes())


if __name__ == "__main__":
    unittest.main()
