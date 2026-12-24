#!/usr/bin/env python3
"""Render baskingspot docgen JSON (schema v1) as an mdBook chapter.

Usage:
    python3 scripts/render_docgen_md.py build/docgen/api.json docs/zig-docs/index.md

The renderer is deliberately deterministic: it emits symbols in docgen
document order, performs no network or timestamp operations, and uses only the
Python standard library.
"""

from __future__ import annotations

import argparse
import html
import json
import sys
from pathlib import Path
from typing import Any
from urllib.parse import quote

PAGE_TITLE = "Zig API reference"
DOCGEN_URL = "https://github.com/baskingspot/docgen"
SUPPORTED_SCHEMA_VERSION = 1


def normalize_newlines(text: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n")


def render_markdown(text: str) -> str:
    """Normalize line endings while preserving raw doc-comment Markdown."""
    return normalize_newlines(text).strip("\n")


def escape_md_inline(text: str) -> str:
    """Escape generated inline text without mangling identifier punctuation.

    FQNs are mostly ``[A-Za-z0-9_.]``. Underscores surrounded by identifier
    characters (``ffi.limited_api``) are left readable because CommonMark does
    not treat intraword underscores as emphasis.
    """
    out: list[str] = []
    for index, char in enumerate(text):
        if char == "\\":
            out.append("\\\\")
        elif char == "`":
            out.append("\\`")
        elif char == "*":
            out.append("\\*")
        elif char == "_":
            prev_char = text[index - 1] if index > 0 else ""
            next_char = text[index + 1] if index + 1 < len(text) else ""
            intraword = (prev_char.isalnum() or prev_char in "._") and (
                next_char.isalnum() or next_char in "._"
            )
            out.append("_" if intraword else "\\_")
        elif char in "[]":
            out.append("\\" + char)
        elif char == "<":
            out.append("&lt;")
        elif char == ">":
            out.append("&gt;")
        elif char == "&":
            out.append("&amp;")
        elif char in "#|~":
            out.append("\\" + char)
        else:
            out.append(char)
    return "".join(out)


def code_span(text: str) -> str:
    """Return a Markdown code span that safely contains text."""
    fence = "`"
    while fence in text:
        fence += "`"
    needs_padding = text.startswith(("`", " ")) or text.endswith(("`", " "))
    padding = " " if needs_padding else ""
    return f"{fence}{padding}{text}{padding}{fence}"


def zig_code_block(signature: str) -> str:
    """Render a Zig signature in a fenced code block a safe fence length."""
    normalized = normalize_newlines(signature).rstrip("\n")
    longest_backtick_run = 0
    current_run = 0
    for char in normalized:
        if char == "`":
            current_run += 1
            longest_backtick_run = max(longest_backtick_run, current_run)
        else:
            current_run = 0
    fence = "`" * max(3, longest_backtick_run + 1)
    return f"{fence}zig\n{normalized}\n{fence}"


def escape_link_destination(url: str) -> str:
    return (
        url.replace("\\", "%5C")
        .replace(" ", "%20")
        .replace("(", "%28")
        .replace(")", "%29")
        .replace("<", "%3C")
        .replace(">", "%3E")
    )


def source_url(package: dict[str, Any], symbol: dict[str, Any]) -> str | None:
    repo_url = package.get("repo_url")
    if not isinstance(repo_url, str) or not repo_url.strip():
        return None

    rev = package.get("rev")
    if not isinstance(rev, str) or not rev.strip():
        rev = "main"
    base = repo_url.strip().rstrip("/")
    file_path = str(symbol["file"])
    line = symbol["line"]
    url = (
        f"{base}/blob/{quote(rev.strip(), safe='/')}/"
        f"{quote(file_path, safe='/')}#L{line}"
    )
    return escape_link_destination(url)


def require_string(mapping: dict[str, Any], key: str, context: str) -> str:
    value = mapping.get(key)
    if not isinstance(value, str) or not value:
        raise ValueError(f"{context}: expected non-empty string for {key!r}")
    return value


def validate_symbol(symbol: Any, index: int) -> dict[str, Any]:
    context = f"symbols[{index}]"
    if not isinstance(symbol, dict):
        raise ValueError(f"{context}: expected object")
    fqn = require_string(symbol, "fqn", context)
    require_string(symbol, "kind", context)
    require_string(symbol, "signature", context)
    require_string(symbol, "file", context)
    depth = symbol.get("depth")
    if not isinstance(depth, int) or isinstance(depth, bool) or depth < 0:
        raise ValueError(f"{context} ({fqn}): expected non-negative integer depth")
    line = symbol.get("line")
    if not isinstance(line, int) or isinstance(line, bool) or line < 1:
        raise ValueError(f"{context} ({fqn}): expected positive integer line")
    docs = symbol.get("docs", "")
    if not isinstance(docs, str):
        raise ValueError(f"{context} ({fqn}): expected string docs")
    return symbol


def build_markdown(data: Any) -> tuple[str, int]:
    if not isinstance(data, dict):
        raise ValueError("docgen JSON root must be an object")

    schema_version = data.get("schema_version")
    if schema_version != SUPPORTED_SCHEMA_VERSION:
        raise ValueError(
            "unsupported docgen schema_version "
            f"{schema_version!r}; expected {SUPPORTED_SCHEMA_VERSION}"
        )

    package = data.get("package")
    if not isinstance(package, dict):
        raise ValueError("docgen JSON missing package object")

    package_name = package.get("name")
    if not isinstance(package_name, str) or not package_name:
        package_name = "package"
    root = package.get("root")
    if not isinstance(root, str) or not root:
        root = "src/root.zig"

    module_docs = data.get("module_docs", "")
    if not isinstance(module_docs, str):
        raise ValueError("docgen JSON module_docs must be a string")

    symbols = data.get("symbols")
    if not isinstance(symbols, list) or not symbols:
        raise ValueError("docgen JSON must contain a non-empty symbols list")

    seen_fqns: set[str] = set()
    rendered_symbols: list[dict[str, Any]] = []
    for index, raw_symbol in enumerate(symbols):
        symbol = validate_symbol(raw_symbol, index)
        fqn = symbol["fqn"]
        if fqn in seen_fqns:
            raise ValueError(f"duplicate symbol FQN: {fqn}")
        seen_fqns.add(fqn)
        rendered_symbols.append(symbol)

    blocks: list[str] = [
        f"# {PAGE_TITLE}",
        (
            f"This reference is generated from {code_span(root)} via "
            f"[baskingspot docgen]({DOCGEN_URL}). It documents the public API of "
            f"the {code_span(package_name)} package."
        ),
    ]

    rendered_module_docs = render_markdown(module_docs)
    if rendered_module_docs:
        blocks.append(rendered_module_docs)

    for symbol in rendered_symbols:
        fqn = symbol["fqn"]
        depth = symbol["depth"]
        heading_level = min(depth + 2, 6)
        anchor = f'<a id="{html.escape(fqn, quote=True)}"></a>'
        heading = f"{'#' * heading_level} {escape_md_inline(fqn)}"
        kind_line = f"**Kind:** {code_span(symbol['kind'])}"
        signature_block = zig_code_block(symbol["signature"])
        symbol_docs = render_markdown(symbol.get("docs", ""))

        blocks.extend([anchor, heading, kind_line, signature_block])
        if symbol_docs:
            blocks.append(symbol_docs)

        url = source_url(package, symbol)
        if url is not None:
            blocks.append(f"[source]({url})")

    markdown = "\n\n".join(blocks).rstrip() + "\n"
    validate_markdown(markdown, rendered_symbols)
    return markdown, len(rendered_symbols)


def validate_markdown(markdown: str, symbols: list[dict[str, Any]]) -> None:
    if not markdown.strip():
        raise ValueError("rendered Markdown is empty")
    if not markdown.startswith(f"# {PAGE_TITLE}\n"):
        raise ValueError(f"rendered Markdown is missing the {PAGE_TITLE!r} heading")

    missing_anchors = []
    for symbol in symbols:
        anchor = f'<a id="{html.escape(symbol["fqn"], quote=True)}"></a>'
        if anchor not in markdown:
            missing_anchors.append(symbol["fqn"])
    if missing_anchors:
        raise ValueError(
            "rendered Markdown is missing anchors for: " + ", ".join(missing_anchors)
        )


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Render docgen JSON (schema v1) as an mdBook chapter."
    )
    parser.add_argument("input", type=Path, help="path to docgen api.json")
    parser.add_argument("output", type=Path, help="path to output index.md")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        data = json.loads(args.input.read_text(encoding="utf-8"))
        markdown, symbol_count = build_markdown(data)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(markdown)
    except (OSError, ValueError) as exc:
        print(f"render_docgen_md.py: {exc}", file=sys.stderr)
        return 1
    print(f"wrote {args.output} ({symbol_count} symbols)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
