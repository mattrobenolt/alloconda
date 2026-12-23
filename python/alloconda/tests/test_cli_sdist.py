"""Tests for the ``alloconda sdist`` CLI command."""

from __future__ import annotations

import tarfile
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.cli import main
from alloconda.cli_helpers import GENERATED_STUB_MARKER, read_project_metadata
from alloconda.cli_sdist import sdist
from alloconda.wheel_builder import format_metadata


def write_project(
    root: Path,
    config: str = "",
    *,
    package_dir: str | None = "python/demo",
) -> None:
    root.mkdir(parents=True, exist_ok=True)
    tool_config = ""
    if package_dir is not None:
        tool_config += f'package-dir = "{package_dir}"\n'
    tool_config += config
    (root / "pyproject.toml").write_text(
        "[project]\n"
        'name = "demo"\n'
        'version = "1.0.0"\n'
        'description = "Demo project"\n'
        'readme = "README.md"\n'
        'license = "MIT"\n'
        'license-files = ["LICENSE"]\n'
        'requires-python = ">=3.14"\n'
        'keywords = ["zig", "python"]\n'
        'authors = [{name = "Alice", email = "alice@example.com"}]\n'
        'dependencies = ["click>=8"]\n'
        "[project.urls]\n"
        'Homepage = "https://example.com"\n'
        "[tool.alloconda]\n" + tool_config
    )
    files = {
        "README.md": "# Demo\n\nHello.\n",
        "LICENSE": "MIT\n",
        "build.zig": "// build\n",
        "build.zig.zon": ".{}\n",
        "src/root.zig": "// root\n",
        "python/demo/__init__.py": '"""Demo."""\n',
    }
    for relative, content in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)


def archive_members(archive_path: Path) -> dict[str, tarfile.TarInfo]:
    with tarfile.open(archive_path, "r:gz") as tf:
        return {member.name: member for member in tf.getmembers()}


def read_member(archive_path: Path, name: str) -> bytes:
    with tarfile.open(archive_path, "r:gz") as tf:
        extracted = tf.extractfile(name)
        assert extracted is not None
        return extracted.read()


def test_sdist_command_creates_archive_with_pkg_info(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "project"
    write_project(root)

    for relative in (
        ".git/HEAD",
        ".zig-cache/cache",
        "zig-out/lib/libdemo.so",
        "zig-pkg/pkg.zig",
        ".venv/bin/python",
        "venv/bin/python",
        ".direnv/direnv.toml",
        ".envrc",
        "dist/old.tar.gz",
        "build/generated.txt",
        "__pycache__/mod.pyc",
        ".pytest_cache/state",
        ".ruff_cache/state",
        ".mypy_cache/state",
        "demo.egg-info/PKG-INFO",
        ".wheeltest/state",
        "tests/test_demo.py",
    ):
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("generated\n")

    outside = tmp_path / "outside.txt"
    outside.write_text("outside\n")
    (root / "escape-file").symlink_to(outside)
    (root / "escape-dir").symlink_to(tmp_path)

    out_dir = tmp_path / "output"
    result = CliRunner().invoke(
        main,
        ["sdist", "--project-dir", str(root), "--out-dir", str(out_dir)],
    )

    assert result.exit_code == 0, result.output
    assert "Built sdist: demo-1.0.0.tar.gz" in result.output
    archive_path = out_dir / "demo-1.0.0.tar.gz"
    assert archive_path.is_file()

    prefix = "demo-1.0.0"
    members = archive_members(archive_path)
    names = set(members)

    assert f"{prefix}/PKG-INFO" in names
    assert f"{prefix}/pyproject.toml" in names
    assert f"{prefix}/build.zig" in names
    assert f"{prefix}/build.zig.zon" in names
    assert f"{prefix}/src/root.zig" in names
    assert f"{prefix}/python/demo/__init__.py" in names
    assert f"{prefix}/README.md" in names
    assert f"{prefix}/LICENSE" in names
    assert f"{prefix}/tests/test_demo.py" in names

    ignored_prefixes = (
        ".git",
        ".zig-cache",
        "zig-out",
        "zig-pkg",
        ".venv",
        "venv",
        ".direnv",
        ".envrc",
        "dist",
        "build",
        "__pycache__",
        ".pytest_cache",
        ".ruff_cache",
        ".mypy_cache",
        "demo.egg-info",
        ".wheeltest",
        "escape-file",
        "escape-dir",
    )
    for ignore in ignored_prefixes:
        assert not any(
            name == f"{prefix}/{ignore}" or name.startswith(f"{prefix}/{ignore}/")
            for name in names
        ), ignore
    assert not any("outside" in name for name in names)
    assert not any(member.issym() or member.islnk() for member in members.values())
    assert all(name.startswith(f"{prefix}/") for name in names)
    assert all(".." not in Path(name).parts for name in names)
    assert all(not name.startswith("/") for name in names)

    pkg_info = read_member(archive_path, f"{prefix}/PKG-INFO").decode()
    metadata = read_project_metadata(root, None)
    assert pkg_info == format_metadata(metadata)
    assert "Metadata-Version: 2.4" in pkg_info
    assert "Author-email: Alice <alice@example.com>" in pkg_info
    assert "Keywords: zig,python" in pkg_info
    assert "License-Expression: MIT" in pkg_info
    assert "License-File: LICENSE" in pkg_info
    assert "Project-URL: Homepage, https://example.com" in pkg_info
    assert "Requires-Dist: click>=8" in pkg_info
    assert pkg_info.endswith("# Demo\n\nHello.\n")


def test_sdist_skips_built_extension_generated_stub_py_typed_and_lock(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_project(root)
    (root / "python" / "demo" / "handwritten.pyi").write_text("# handwritten\n")
    (root / "python" / "demo" / "_demo.cpython-315-aarch64-linux-gnu.so").write_bytes(
        b"\x7fELF"
    )
    (root / "python" / "demo" / "_demo.pyi").write_text(
        f"{GENERATED_STUB_MARKER}. Do not edit.\n\ndef hello() -> str: ...\n"
    )
    (root / "python" / "demo" / "py.typed").write_text("")
    (root / "uv.lock").write_text("version = 1\n")

    result = CliRunner().invoke(
        main, ["sdist", "--project-dir", str(root), "--out-dir", str(tmp_path / "out")]
    )

    assert result.exit_code == 0, result.output
    names = set(archive_members(tmp_path / "out" / "demo-1.0.0.tar.gz"))
    prefix = "demo-1.0.0"
    assert f"{prefix}/python/demo/__init__.py" in names
    assert f"{prefix}/python/demo/handwritten.pyi" in names
    assert f"{prefix}/python/demo/_demo.cpython-315-aarch64-linux-gnu.so" not in names
    assert f"{prefix}/python/demo/_demo.pyi" not in names
    assert f"{prefix}/python/demo/py.typed" not in names
    assert f"{prefix}/uv.lock" not in names


def test_sdist_default_out_dir_is_dist(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "project"
    write_project(root)
    monkeypatch.chdir(root)

    result = CliRunner().invoke(main, ["sdist"])

    assert result.exit_code == 0, result.output
    assert (root / "dist" / "demo-1.0.0.tar.gz").is_file()


def test_sdist_honors_config_out_dir_include_and_exclude(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "project"
    write_project(
        root,
        'out-dir = "release-artifacts"\n'
        'include = ["*.pyi"]\n'
        'exclude = ["tests/*", "extra.txt", "docs/*"]\n',
    )
    extra_files = {
        "stubs/demo.pyi": "class Demo: ...\n",
        "tests/test_demo.py": "def test_demo(): pass\n",
        "extra.txt": "extra\n",
        "docs/notes.md": "notes\n",
        "notes.txt": "not included by allowlist\n",
    }
    for relative, content in extra_files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    monkeypatch.chdir(tmp_path)

    result = CliRunner().invoke(sdist, ["--project-dir", str(root)])

    assert result.exit_code == 0, result.output
    archive_path = root / "release-artifacts" / "demo-1.0.0.tar.gz"
    assert archive_path.is_file()
    names = set(archive_members(archive_path))
    prefix = "demo-1.0.0"
    assert f"{prefix}/stubs/demo.pyi" in names
    assert f"{prefix}/pyproject.toml" in names
    assert f"{prefix}/build.zig" in names
    assert f"{prefix}/build.zig.zon" in names
    assert f"{prefix}/README.md" in names
    assert f"{prefix}/LICENSE" in names
    assert f"{prefix}/src/root.zig" in names
    assert f"{prefix}/python/demo/__init__.py" in names
    assert f"{prefix}/tests/test_demo.py" not in names
    assert f"{prefix}/extra.txt" not in names
    assert f"{prefix}/docs/notes.md" not in names
    assert f"{prefix}/notes.txt" not in names


def test_sdist_flag_out_dir_overrides_config(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root, 'out-dir = "configured"\n')
    out_dir = tmp_path / "explicit"

    result = CliRunner().invoke(
        sdist, ["--project-dir", str(root), "--out-dir", str(out_dir)]
    )

    assert result.exit_code == 0, result.output
    assert (out_dir / "demo-1.0.0.tar.gz").is_file()
    assert not (root / "configured").exists()


def test_sdist_creates_nested_output_directory(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)
    out_dir = tmp_path / "nested" / "release" / "dist"

    result = CliRunner().invoke(
        sdist, ["--project-dir", str(root), "--out-dir", str(out_dir)]
    )

    assert result.exit_code == 0, result.output
    assert (out_dir / "demo-1.0.0.tar.gz").is_file()


def test_sdist_error_when_project_directory_missing(tmp_path: Path) -> None:
    missing = tmp_path / "missing"

    result = CliRunner().invoke(sdist, ["--project-dir", str(missing)])

    assert result.exit_code == 1
    assert "Project directory not found" in result.output


def test_sdist_error_when_pyproject_missing(tmp_path: Path) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()

    result = CliRunner().invoke(sdist, ["--project-dir", str(empty)])

    assert result.exit_code == 1
    assert "pyproject.toml not found" in result.output


def test_sdist_error_when_no_pyproject_found_from_cwd(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)

    result = CliRunner().invoke(sdist, [])

    assert result.exit_code == 1
    assert "Could not find pyproject.toml" in result.output
    assert "--project-dir" in result.output


def test_sdist_error_when_out_dir_is_a_file(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root)
    blocked = tmp_path / "blocked"
    blocked.write_text("not a directory\n")

    result = CliRunner().invoke(
        sdist, ["--project-dir", str(root), "--out-dir", str(blocked)]
    )

    assert result.exit_code != 0
    assert "--out-dir" in result.output
    assert "is a file" in result.output


def test_sdist_help_lists_options() -> None:
    result = CliRunner().invoke(sdist, ["--help"])

    assert result.exit_code == 0, result.output
    assert "--project-dir" in result.output
    assert "--out-dir" in result.output
    assert "default: dist/" in result.output

    main_result = CliRunner().invoke(main, ["--help"])
    assert main_result.exit_code == 0, main_result.output
    assert "sdist" in main_result.output
